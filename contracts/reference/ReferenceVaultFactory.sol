// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {IWeselfVaultFactory} from "../interfaces/IWeselfVaultFactory.sol";

/// @notice Minimal vault: holds USDC for exactly one owner, who alone can withdraw.
contract ReferenceVault {
    address public owner;
    bool private initialised;

    function initialise(address o) external {
        require(!initialised, "initialised");
        initialised = true;
        owner = o;
    }

    receive() external payable {}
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

    /// @notice Bind an id to its owner. Callable by the owner only, so nobody can
    ///         claim an id on someone else's behalf.
    function bind(bytes32 weselfId) external returns (bytes32 id) {
        id = keccak256(abi.encode(weselfId, msg.sender));
        _ownerOf[id] = msg.sender;
        emit Bound(id, weselfId, msg.sender);
    }

    function idFor(bytes32 weselfId, address owner) public pure returns (bytes32) {
        return keccak256(abi.encode(weselfId, owner));
    }

    /// @dev Answerable before deployment. Never reverts.
    function isSoleOwner(bytes32 id, address account) external view returns (bool) {
        return account != address(0) && _ownerOf[id] == account;
    }
}
