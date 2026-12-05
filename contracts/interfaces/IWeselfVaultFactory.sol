// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title IWeselfVaultFactory
/// @notice Implemented by every product factory that deploys per-user or per-group
///         CREATE2 clones: SafemiFactory, GroupVaultFactory, and any successor.
/// @dev The spine does NOT duplicate salt derivation. PolicyExecutor's destination
///      allowlist calls predictVault() on a registered factory, so there is exactly
///      one source of truth per product and no possibility of the spine and a factory
///      disagreeing about an address.
interface IWeselfVaultFactory {
    /// @notice Deterministic clone address for `id`, whether or not it is deployed.
    /// @param id The bound subjectId: idFor(weselfIdBytes32, owner) for per-user vaults,
    ///           or idFor(groupId, admin) for group vaults. Never a raw layer-1 hash.
    /// @dev MUST be pure with respect to chain state and MUST NOT revert for an
    ///      undeployed id. The spine watches addresses before they exist.
    function predictVault(bytes32 id) external view returns (address);

    /// @notice Whether the clone for `id` has been deployed yet.
    /// @dev Off-chain consumers only; PolicyExecutor never calls this.
    function isDeployed(bytes32 id) external view returns (bool);

    /// @notice True only if `account` is the SOLE owner of the vault for `id`.
    /// @dev Load-bearing. PolicyExecutor calls this before every autonomous move, so
    ///      it enforces two rulings at once: money can only reach a vault the user
    ///      alone owns, and no standing rule can ever fund a multi-party pool.
    ///      Safemi: true iff id is bound to account.
    ///      Parte:  GroupVaultFactory -> always false (multi-party vaults never accept
    ///              standing rules); PersonalVaultFactory -> true iff id is bound to account.
    ///      MUST NOT revert for an undeployed id.
    function isSoleOwner(bytes32 id, address account) external view returns (bool);

    /// @notice Deploy the clone for `id`. MUST be idempotent: return the existing
    ///         address rather than reverting if already deployed.
    /// @dev Lets a deposit land before the user has ever opened the product.
    ///      MUST revert (NotBound) if `id` has no established owner.
    function ensureVault(bytes32 id) external returns (address);
}
