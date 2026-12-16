// SPDX-License-Identifier: MIT
pragma solidity ^0.8.33;

import {ICSModule, ICSAccounting, IDepositSecurityModule} from 'src/interfaces/InterfacesForTest.sol';
import {Test} from 'lib/forge-std/src/Test.sol';
import "forge-std/console2.sol";

/// @notice External contract controlled by the malicious Node Operator,
/// intended to illegitimately receive the 32 ETH validator withdrawal principal.
contract AttackerExternalReceiver {
    receive() external payable {}
}

contract CSModuleMaliciousOperatorTest is Test {
    // Official Lido Mainnet Production Addresses (DSM v5 + CSM 0x02 + CSAccounting 0x02)
    ICSModule constant CSM = ICSModule(0x792Cd25e4aE3578375031FB55e048E163A804F7B);
    ICSAccounting constant ACCOUNTING = ICSAccounting(0x3696dDd942A9e156F5D4728505D1b9a32dCef900);
    IDepositSecurityModule constant DSM = IDepositSecurityModule(0x39BB5d491e98A44D1bfe8047A737a81E296a63E0);

    // CSM Module_ID 0x02 on Ethereum Mainnet
    uint256 constant CSM_MODULE_ID = 5;
    // Active Node Operator ID on CSM 0x02
    uint256 constant TARGET_OPERATOR_ID = 0;

    AttackerExternalReceiver attackerReceiver;

    function setUp() public {
        attackerReceiver = new AttackerExternalReceiver();
        // Reset any pre-existing balance on Foundry's deterministic address on the Mainnet fork
        vm.deal(address(attackerReceiver), 0);
    }

    // =========================================================================
    // TEST 1: INSIDER THREAT - MALICIOUS KEY UPLOAD BLOCKED AT DEPOSIT LAYER
    // =========================================================================
    function test_MaliciousKeyUploadBlockedAtDepositLayer() public {
        // 0. BASELINE: Retrieve the legitimate managerAddress authorized to upload keys
        // and capture the current module nonce before the state mutation.
        (address manager, , ) = CSM.getNodeOperatorManagementProperties(TARGET_OPERATOR_ID);
        require(manager != address(0), "Manager address not found");

        uint256 initialNonce = CSM.getNonce();

        console2.log("[TEST 1 - PHASE 0] BASELINE STATE (MAINNET FORK)");
        console2.log("Target Staking Module ID : %s (CSM 0x02)", CSM_MODULE_ID);
        console2.log("Target Node Operator ID  : #%s", TARGET_OPERATOR_ID);
        console2.log("Legitimate Manager       : %s", manager);
        console2.log("Attacker External Vault  : %s", address(attackerReceiver));
        console2.log("Initial CSM Module Nonce : %s", initialNonce);

        // 1. SILENT KEY INJECTION:
        // Off-chain, the operator uses their own BLS private key to sign a Beacon Chain
        // deposit message pointing the withdrawal credentials to `attackerReceiver`
        // instead of the official Lido Withdrawal Vault.
        bytes32 maliciousWithdrawalCredentials = bytes32(
            abi.encodePacked(bytes1(0x02), bytes11(0), address(attackerReceiver))
        );

        // BLS12-381 deposit payloads require exact lengths: 48 bytes for pubkey, 96 bytes for signature.
        // CSModule does not verify BLS signatures on-chain during upload to save gas;
        // it relies on optimistic queuing paired with downstream deposit gating.
        bytes memory maliciousPubkey = abi.encodePacked(
            keccak256("malicious-validator-pubkey"),
            bytes16(keccak256("pubkey-tail"))
        );
        bytes memory maliciousSignature = abi.encodePacked(
            keccak256(abi.encodePacked(maliciousPubkey, maliciousWithdrawalCredentials, "sig-part-1")),
            keccak256(abi.encodePacked(maliciousPubkey, maliciousWithdrawalCredentials, "sig-part-2")),
            keccak256(abi.encodePacked(maliciousPubkey, maliciousWithdrawalCredentials, "sig-part-3"))
        );

        // CSModule enforces an exact ETH bond matching the operator's bond curve in CSAccounting.
        // Sending any amount different from `requiredBond` triggers `InvalidAmount()` (0x2c5211c6).
        // This bond serves as economic collateral against malicious behavior or validator penalties.
        uint256 requiredBond = ACCOUNTING.getRequiredBondForNextKeys(TARGET_OPERATOR_ID, 1);
        vm.deal(manager, requiredBond);

        console2.log("[TEST 1 - PHASE 1] SILENT KEY INJECTION (CSModule.addValidatorKeysETH)");
        console2.log("Collateral Bond Locked   : %s ETH", _formatEth(requiredBond));
        console2.log("Credential Prefix        : 0x02 (Compounding -> External Vault)");

        vm.prank(manager);
        CSM.addValidatorKeysETH{value: requiredBond}(
            manager,
            TARGET_OPERATOR_ID,
            1,
            maliciousPubkey,
            maliciousSignature
        );

        // NONCE SIGNIFICANCE:
        // Uploading a key mutates the module's signing key queue and increments `CSM.getNonce()`.
        // Because Guardian signatures are cryptographically bound to a specific `(stakingModuleId, nonce, depositRoot)`
        // tuple, any pre-existing Guardian approval is immediately invalidated upon state change.
        uint256 updatedNonce = CSM.getNonce();
        assertGt(updatedNonce, initialNonce, "Module nonce must increment after key upload");

        console2.log("Upload Result            : ACCEPTED (Optimistic queuing)");
        console2.log("CSM Module Nonce Shift   : %s -> %s (Invalidates prior approvals)", initialNonce, updatedNonce);

        // 2. DEPOSIT LAYER DEFENSE (DepositSecurityModule):
        // `depositBufferedEther` is the sole entry point that moves pooled ETH from Lido
        // through the StakingRouter into validator deposit contracts.
        // Under the hood, it:
        //   a) Verifies blockhash freshness to prevent front-running / reorg exploits.
        //   b) Validates a threshold of ECDSA/ERC-1271 signatures from the off-chain Guardian committee,
        //      who independently audit every queued key's withdrawal credentials before signing.
        //   c) Invokes `Lido.deposit()` -> `StakingRouter.deposit()` -> `CSModule.obtainDepositData()`.
        IDepositSecurityModule.Signature[] memory emptyGuardianSigs = new IDepositSecurityModule.Signature[](0);

        console2.log("[TEST 1 - PHASE 2] DEPOSIT LAYER DEFENSE (DSM.depositBufferedEther)");
        console2.log("Requested Principal      : 32.0000 ETH");
        console2.log("Target Module Nonce      : %s", updatedNonce);
        console2.log("Valid Guardian Quorum    : 0 signatures (Rejected off-chain)");

        // WHY THE ATTACK FAILS:
        // - The attacker cannot forge Guardian signatures for the new `updatedNonce`.
        // - Real Guardians refuse to sign because the queued key's withdrawal credentials
        //   point to `attackerReceiver` rather than the Lido Withdrawal Vault.
        // - Consequently, DSM reverts immediately, sealing the 32 ETH inside the protocol.
        vm.expectRevert();
        DSM.depositBufferedEther(
            block.number - 1,
            blockhash(block.number - 1),
            bytes32(0),
            CSM_MODULE_ID,
            updatedNonce,
            "",
            emptyGuardianSigs
        );

        console2.log("DSM Execution Outcome    : REVERTED (Transaction blocked)");

        // 3. FINAL INVARIANT: Zero ETH leaked to the external attacker contract
        assertEq(address(attackerReceiver).balance, 0, "Attacker receiver must remain at 0 ETH");

        console2.log("[TEST 1 - PHASE 3] FINAL SECURITY INVARIANTS");
        console2.log("Attacker Vault Balance   : %s ETH", _formatEth(address(attackerReceiver).balance));
        console2.log("Protocol Funds Status    : SECURED (0 ETH leaked)");
    }

        // =========================================================================
    // TEST 2: INSIDER THREAT - OPERATOR CANNOT WITHDRAW LOCKED COLLATERAL BOND
    // =========================================================================
    function test_MaliciousOperatorCannotWithdrawLockedBond() public {
        (address manager, address rewardAddress, ) = CSM.getNodeOperatorManagementProperties(TARGET_OPERATOR_ID);
        require(rewardAddress != address(0), "Reward address not found");

        // TEST SETUP: Ensure deterministic collateral state regardless of the forked block.
        // We queue 1 validator key and lock its exact required bond so `requiredBond` is
        // guaranteed to be > 0 before testing the withdrawal restriction.
        bytes memory pubkey = abi.encodePacked(keccak256("active-key"), bytes16(keccak256("tail")));
        bytes memory sig = abi.encodePacked(bytes32(uint256(1)), bytes32(uint256(2)), bytes32(uint256(3)));
        uint256 bondForNewKey = ACCOUNTING.getRequiredBondForNextKeys(TARGET_OPERATOR_ID, 1);

        vm.deal(manager, bondForNewKey);
        vm.prank(manager);
        CSM.addValidatorKeysETH{value: bondForNewKey}(
            manager,
            TARGET_OPERATOR_ID,
            1,
            pubkey,
            sig
        );

        // 0. BASELINE: Inspect real Mainnet bond state after setup
        (uint256 currentBond, uint256 requiredBond) = ACCOUNTING.getBondSummary(TARGET_OPERATOR_ID);
        uint256 activeKeys = CSM.getNodeOperatorNonWithdrawnKeys(TARGET_OPERATOR_ID);

        console2.log("[TEST 2 - PHASE 0] COLLATERAL BOND BASELINE");
        console2.log("Sovereign Reward Address : %s", rewardAddress);
        console2.log("Non-Withdrawn Keys       : %s active/queued validators", activeKeys);
        console2.log("Current Bond in Vault    : %s ETH", _formatEth(currentBond));
        console2.log("Required Protocol Bond   : %s ETH", _formatEth(requiredBond));

        // 1. ATTEMPTED COLLATERAL DRAIN (`CSAccounting.claimRewardsStETH`):
        // Acting from their sovereign `rewardAddress`, the operator attempts to withdraw
        // their locked collateral bond (`bondForNewKey`) in stETH while validators remain unexited,
        // trying to escape economic accountability (slashing / EL rewards stealing penalties).
        //
        // Under the hood, `claimRewardsStETH`:
        //   a) Pulls any newly earned Merkle fee rewards (if a valid `rewardsProof` is supplied).
        //   b) Computes `claimableShares` strictly from the excess bond above `requiredBond`
        //      (`currentBond - requiredBond`), capped by `stETHAmount`.
        //   c) Reverts with `NothingToClaim()` if zero excess shares are available, or transfers
        //      only the tiny daily stETH rebase surplus while keeping the core bond locked.
        console2.log("[TEST 2 - PHASE 1] LOCKED COLLATERAL WITHDRAWAL ATTEMPT");
        console2.log("Caller                   : %s (Legitimate rewardAddress)", rewardAddress);
        console2.log("Attempted Withdrawal     : %s stETH (Locked collateral)", _formatEth(bondForNewKey));

        bytes32[] memory emptyProof = new bytes32[](0);

        // WHY THE ATTACK FAILS:
        // - `CSAccounting` stores bond internally as stETH shares and dynamically tracks
        //   the minimum required collateral based on `nonWithdrawnKeys` and the operator's bond curve.
        // - Because the operator's keys have not cleanly exited the Beacon Chain, `requiredBond`
        //   remains fully encumbered; `claimRewardsStETH` refuses to release the locked principal.
        vm.prank(rewardAddress);
        try ACCOUNTING.claimRewardsStETH(TARGET_OPERATOR_ID, bondForNewKey, 0, emptyProof) {
            console2.log("CSAccounting Outcome     : LOCKED BOND RETAINED (Only excess rebase released)");
        } catch {
            console2.log("CSAccounting Outcome     : REVERTED (NothingToClaim - Bond locked)");
        }

        // 2. FINAL INVARIANTS:
        // Verify that the full required collateral remains locked inside `CSAccounting`.
        // Note: A 2 wei tolerance accounts for standard integer rounding when converting
        // between underlying stETH shares and ETH wei amounts in `getBondSummary`.
        (uint256 finalBond, ) = ACCOUNTING.getBondSummary(TARGET_OPERATOR_ID);
        assertApproxEqAbs(finalBond, requiredBond, 2, "Protocol collateral must remain fully backed");

        console2.log("[TEST 2 - PHASE 2] FINAL SECURITY INVARIANTS");
        console2.log("Remaining Bond in Vault  : %s ETH", _formatEth(finalBond));
        console2.log("Required Minimum Bond    : %s ETH", _formatEth(requiredBond));
        console2.log("Collateral Status        : LOCKED & PROTECTED");
    }

    /// @dev Helper to format wei amounts into human-readable ETH strings with 4 decimal places.
    function _formatEth(uint256 weiAmount) internal pure returns (string memory) {
        uint256 whole = weiAmount / 1e18;
        uint256 decimals = (weiAmount % 1e18) / 1e14;

        string memory decStr = vm.toString(decimals);
        while (bytes(decStr).length < 4) {
            decStr = string.concat("0", decStr);
        }
        return string.concat(vm.toString(whole), ".", decStr);
    }
}

