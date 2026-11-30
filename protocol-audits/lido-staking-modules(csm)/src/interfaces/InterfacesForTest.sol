// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

interface ICSModule {
    function addValidatorKeysETH(
        address from,
        uint256 nodeOperatorId,
        uint256 keysCount,
        bytes calldata publicKeys,
        bytes calldata signatures
    ) external payable;

    function getNodeOperatorManagementProperties(uint256 nodeOperatorId)
        external
        view
        returns (address managerAddress, address rewardAddress, bool extendedManagerPermissions);

    function getNodeOperatorNonWithdrawnKeys(uint256 nodeOperatorId) external view returns (uint256);
    function getNonce() external view returns (uint256);
}

interface ICSAccounting {
    function getRequiredBondForNextKeys(uint256 nodeOperatorId, uint256 additionalKeys)
        external
        view
        returns (uint256);

    function getBondSummary(uint256 nodeOperatorId)
        external
        view
        returns (uint256 current, uint256 required);

     function claimRewardsStETH(
        uint256 nodeOperatorId,
        uint256 stETHAmount,
        uint256 cumulativeFee,
        bytes32[] calldata rewardsProof
    ) external returns (uint256 claimedShares);
}


interface IDepositSecurityModule {
    struct Signature {
        bytes32 r;
        bytes32 vs;
    }

    function depositBufferedEther(
        uint256 blockNumber,
        bytes32 blockHash,
        bytes32 depositRoot,
        uint256 stakingModuleId,
        uint256 nonce,
        bytes calldata depositCalldata,
        Signature[] calldata sortedGuardianSignatures
    ) external;
}
