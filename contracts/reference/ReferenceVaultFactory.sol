// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {IWeselfVaultFactory} from "../interfaces/IWeselfVaultFactory.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @notice Minimal vault: holds USDC for exactly one owner, who alone can withdraw.
contract ReferenceVault {
    using SafeERC20 for IERC20;

    address public constant USDC = 0x3600000000000000000000000000000000000000;

    event Withdrawn(address indexed to, uint256 amount);

    error NotOwner();
    error ZeroTo();
    error NothingToSweep();

    address public owner;
    bool private initialised;

    function initialise(address o) external {
        require(!initialised, "initialised");
        initialised = true;
        owner = o;
    }

    /// @notice Accepts a native USDC send.
    /// @dev NOT dead code on Arc. Native USDC and the ERC-20 at 0x3600...0000 share
    ///      one balance through the precompile, so a plain value transfer here raises
    ///      the same balance withdrawTo sweeps. Without this, that send reverts.
    ///      The executor never invokes it -- it moves value through the ERC-20
    ///      interface, which Arc permits to a contract with no receive() at all.
    receive() external payable {}

    /// @notice Move the full USDC balance out. Owner only.
    /// @dev A vault with no exit is not a vault. This function is why the ecosystem
    ///      guarantee reads "griefing, not theft": a compromised spine can only move a
    ///      user's funds somewhere that user can still empty. Any product factory
    ///      copying this reference MUST carry an equivalent.
    ///
    ///      Sweeps the ERC-20 balance, which covers value that arrived either way.
    ///      No ReentrancyGuard: there is no state to corrupt and ERC-20 transfer does
    ///      not call back. No amount parameter: this is a reference, not a product
    ///      vault -- those will want partial withdrawal.
    ///
    ///      This is NOT a blocklist escape hatch. A blocklisted address cannot
    ///      originate any transaction on Arc, because gas is USDC and paying it is a
    ///      transfer from a blocked origin. It serves an owner choosing a different
    ///      destination, nothing more.
    function withdrawTo(address to) external returns (uint256 amount) {
        if (msg.sender != owner) revert NotOwner();
        if (to == address(0)) revert ZeroTo();
        amount = IERC20(USDC).balanceOf(address(this));
        if (amount == 0) revert NothingToSweep();
        IERC20(USDC).safeTransfer(to, amount);
        emit Withdrawn(to, amount);
    }
}

/// @title ReferenceVaultFactory
/// @notice Reference implementation of IWeselfVaultFactory. Product factories
///         (SafemiFactory, GroupVaultFactory) should match these guarantees.
/// @dev The owner is part of the CREATE2 salt. This is deliberate and load-bearing:
///      with only weselfId in the salt, an attacker can front-run ensureVault() and
///      permanently squat a user's deterministic address. With the owner in the salt,
///      a squatter simply deploys a different address that harms nobody, and sole
///      ownership becomes provable before deployment rather than looked up after it.
contract ReferenceVaultFactory is IWeselfVaultFactory {
    address public immutable implementation;

    event VaultDeployed(bytes32 indexed id, address indexed owner, address vault);
    event Bound(bytes32 indexed id, bytes32 indexed weselfId, address indexed owner);

    error NotBound();
    error ZeroOwner();

    constructor() {
        implementation = address(new ReferenceVault());
        ReferenceVault(payable(implementation)).initialise(address(0xdead));
    }

    /// @dev `id` MUST be keccak256(abi.encode(weselfId, owner)), computed by the caller.
    function _salt(bytes32 id) private pure returns (bytes32) { return id; }

    function predictVault(bytes32 id) public view returns (address) {
        return Clones.predictDeterministicAddress(implementation, _salt(id), address(this));
    }

    function isDeployed(bytes32 id) public view returns (bool) {
        return predictVault(id).code.length > 0;
    }

    /// @dev Idempotent by contract: never reverts if the clone already exists.
    function ensureVault(bytes32 id) external returns (address vault) {
        vault = predictVault(id);
        // An unbound id has owner address(0). Deploying then would permanently create
        // an ownerless vault at a deterministic address, and initialise() is one-shot.
        // Anyone can compute a victim's id from public data, so this MUST be checked.
        if (_ownerOf[id] == address(0)) revert NotBound();
        if (vault.code.length == 0) {
            Clones.cloneDeterministic(implementation, _salt(id));
            ReferenceVault(payable(vault)).initialise(_ownerOf[id]);
            emit VaultDeployed(id, _ownerOf[id], vault);
        }
    }

    mapping(bytes32 => address) private _ownerOf;

    /// @notice Bind an id to its owner. PERMISSIONLESS: anyone may bind on anyone's
    ///         behalf, because the owner sits inside the id and the mapping is
    ///         therefore self-authenticating. A caller can only ever write
    ///         _ownerOf[idFor(w, X)] = X, so binding for a stranger records that
    ///         stranger as the owner and buys the caller nothing but a gas bill.
    /// @dev    Permissionless on purpose. It removes a user transaction from every
    ///         product's onboarding and removes the NotBound failure mode from the
    ///         auto-save path entirely. bind confers NO authority: registerRule still
    ///         demands msg.sender == user, and funds still move only under a Permit2
    ///         allowance the user granted themselves.
    ///
    ///         Idempotent, and that is load-bearing rather than a gas optimisation.
    ///         If a second bind reverted, anyone could front-run a user's bind and
    ///         make their transaction fail for free.
    function bind(bytes32 weselfId, address owner) external returns (bytes32 id) {
        if (owner == address(0)) revert ZeroOwner();
        id = idFor(weselfId, owner);
        if (_ownerOf[id] != address(0)) return id;
        _ownerOf[id] = owner;
        emit Bound(id, weselfId, owner);
    }

    function idFor(bytes32 weselfId, address owner) public pure returns (bytes32) {
        return keccak256(abi.encode(weselfId, owner));
    }

    /// @dev Answerable before deployment. Never reverts.
    function isSoleOwner(bytes32 id, address account) external view returns (bool) {
        return account != address(0) && _ownerOf[id] == account;
    }
}
