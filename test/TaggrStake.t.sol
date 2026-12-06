// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.37;

import {Test} from "forge-std/Test.sol";
import {TaggrToken} from "../src/TaggrToken.sol";
import {TaggrStake} from "../src/TaggrStake.sol";

contract TaggrStakeTest is Test {
    uint256 internal constant CANISTER_PK = 0xC0FFEE;

    address internal canister;
    TaggrToken internal token;
    TaggrStake internal st;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");
    address internal nominee = makeAddr("nominee");

    uint256 internal constant WEEK = 7 days;

    function setUp() public {
        canister = vm.addr(CANISTER_PK);
        token = new TaggrToken(canister, canister);
        st = new TaggrStake(token);
        _fund(alice, 1000e18);
        _fund(bob, 1000e18);
        _fund(carol, 1000e18);
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    function _fund(address who, uint256 amount) internal {
        vm.prank(canister);
        token.mint(who, amount);
        vm.prank(who);
        token.approve(address(st), type(uint256).max);
    }

    function _stake(address who, uint256 amount) internal {
        _stake(who, amount, WEEK);
    }

    function _stake(address who, uint256 amount, uint256 delay) internal {
        vm.prank(who);
        st.stake(amount, delay);
    }

    /// Ages all current stake past HANDOVER_DELAY so it can back nominations.
    function _age() internal {
        vm.warp(vm.getBlockTimestamp() + 30 days);
    }

    function _propose(address who, address candidate) internal returns (uint256 id) {
        vm.prank(who);
        id = st.proposeController(candidate);
    }

    function _back(address who, uint256 id) internal {
        vm.prank(who);
        st.back(id);
    }

    function _weight(uint256 id) internal view returns (uint256 w) {
        (,,, w) = st.nominations(id);
    }

    function _active(address who) internal view returns (uint256 amount) {
        (amount,) = st.stakeOf(who);
    }

    /// Makes the stake contract the token controller via the canister-signed nomination.
    function _handOverToStake() internal {
        uint256 nonce = token.nominationNonce();
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(CANISTER_PK, token.nominateControllerDigest(address(st), nonce));
        token.nominateControllerWithAuthorization(address(st), nonce, abi.encodePacked(r, s, v));
        st.acceptTokenController();
        assertEq(token.controller(), address(st));
    }

    // ------------------------------------------------------------------
    // Staking
    // ------------------------------------------------------------------

    function testStakeLocksTokens() public {
        _stake(alice, 100e18, 30 days);
        assertEq(token.balanceOf(address(st)), 100e18);
        assertEq(st.totalLocked(), 100e18);
        assertEq(st.totalActive(), 100e18);
        (uint256 amount, uint256 delay) = st.stakeOf(alice);
        assertEq(amount, 100e18);
        assertEq(delay, 30 days);
        assertEq(st.lastActiveAt(alice), vm.getBlockTimestamp());
    }

    function testStakeRejectsZeroAmount() public {
        vm.prank(alice);
        vm.expectRevert(TaggrStake.ZeroAmount.selector);
        st.stake(0, WEEK);
    }

    function testStakeRejectsDelayOutOfBounds() public {
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.InvalidWithdrawalDelay.selector, WEEK - 1));
        st.stake(1, WEEK - 1);
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.InvalidWithdrawalDelay.selector, 90 days + 1));
        st.stake(1, 90 days + 1);
        st.stake(1, 90 days);
        vm.stopPrank();
    }

    function testDelayIsIncreaseOnly() public {
        _stake(alice, 1e18, 30 days);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.WithdrawalDelayDecrease.selector, 29 days, 30 days));
        st.stake(1e18, 29 days);
        _stake(alice, 1e18, 60 days);
        assertEq(st.withdrawalDelayOf(alice), 60 days);
    }

    function testStakeWhileUnlockingReverts() public {
        _stake(alice, 1e18);
        vm.startPrank(alice);
        st.startUnlock();
        vm.expectRevert(TaggrStake.Unlocking.selector);
        st.stake(1e18, WEEK);
        vm.stopPrank();
    }

    function testUnlockAndWithdrawAfterOwnDelay() public {
        _stake(alice, 100e18, 20 days);
        vm.startPrank(alice);
        st.startUnlock();
        assertEq(st.totalActive(), 0);
        assertEq(st.totalLocked(), 100e18);
        assertEq(_active(alice), 0);

        uint256 availableAt = vm.getBlockTimestamp() + 20 days;
        vm.warp(availableAt - 1);
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.WithdrawalDelayNotElapsed.selector, availableAt));
        st.withdraw();

        vm.warp(availableAt);
        st.withdraw();
        vm.stopPrank();
        assertEq(token.balanceOf(alice), 1000e18);
        assertEq(st.totalLocked(), 0);
        assertEq(st.withdrawalDelayOf(alice), 0);
    }

    function testStartUnlockTwiceReverts() public {
        _stake(alice, 1e18);
        vm.startPrank(alice);
        st.startUnlock();
        vm.expectRevert(TaggrStake.Unlocking.selector);
        st.startUnlock();
        vm.stopPrank();
    }

    function testStartUnlockWithoutStakeReverts() public {
        vm.prank(alice);
        vm.expectRevert(TaggrStake.NotStaked.selector);
        st.startUnlock();
    }

    function testCancelUnlockRestoresActive() public {
        _stake(alice, 100e18);
        vm.startPrank(alice);
        st.startUnlock();
        vm.warp(vm.getBlockTimestamp() + 1 days);
        st.cancelUnlock();
        vm.stopPrank();
        assertEq(st.totalActive(), 100e18);
        assertEq(_active(alice), 100e18);
        assertEq(st.unlockStartedAt(alice), 0);
        assertEq(st.lastActiveAt(alice), vm.getBlockTimestamp());
    }

    function testCancelOrWithdrawWhenNotUnlockingReverts() public {
        _stake(alice, 1e18);
        vm.startPrank(alice);
        vm.expectRevert(TaggrStake.NotUnlocking.selector);
        st.cancelUnlock();
        vm.expectRevert(TaggrStake.NotUnlocking.selector);
        st.withdraw();
        vm.stopPrank();
    }

    function testBatchStakeOf() public {
        _stake(alice, 10e18, WEEK);
        _stake(bob, 20e18, 50 days);
        vm.prank(bob);
        st.startUnlock();
        address[] memory who = new address[](3);
        who[0] = alice;
        who[1] = bob;
        who[2] = carol;
        (uint256[] memory amounts, uint256[] memory delays) = st.stakeOf(who);
        assertEq(amounts[0], 10e18);
        assertEq(amounts[1], 0);
        assertEq(amounts[2], 0);
        assertEq(delays[0], WEEK);
        assertEq(delays[1], 50 days);
        assertEq(delays[2], 0);
    }

    // ------------------------------------------------------------------
    // Activity
    // ------------------------------------------------------------------

    function testMarkInactiveAfterPeriod() public {
        _stake(alice, 100e18);
        uint256 inactiveAt = vm.getBlockTimestamp() + 270 days;
        vm.warp(inactiveAt - 1);
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.StillActive.selector, inactiveAt));
        st.markInactive(alice);

        vm.warp(inactiveAt);
        vm.prank(bob);
        st.markInactive(alice);
        assertEq(st.totalActive(), 0);
        assertEq(st.totalLocked(), 100e18);
        assertEq(_active(alice), 0);

        vm.expectRevert(TaggrStake.NotActive.selector);
        st.markInactive(alice);
    }

    function testMarkInactiveOnUnlockingReverts() public {
        _stake(alice, 1e18);
        vm.prank(alice);
        st.startUnlock();
        vm.warp(vm.getBlockTimestamp() + 300 days);
        vm.expectRevert(TaggrStake.NotActive.selector);
        st.markInactive(alice);
    }

    function testHeartbeatPostponesAndReactivates() public {
        _stake(alice, 100e18);
        vm.warp(vm.getBlockTimestamp() + 200 days);
        vm.prank(alice);
        st.heartbeat();
        vm.warp(vm.getBlockTimestamp() + 200 days);
        vm.expectRevert();
        st.markInactive(alice);

        vm.warp(vm.getBlockTimestamp() + 70 days);
        st.markInactive(alice);
        vm.prank(alice);
        st.heartbeat();
        assertEq(st.totalActive(), 100e18);
        assertEq(_active(alice), 100e18);
    }

    function testHeartbeatWhileUnlockingReverts() public {
        _stake(alice, 1e18);
        vm.startPrank(alice);
        st.startUnlock();
        vm.expectRevert(TaggrStake.Unlocking.selector);
        st.heartbeat();
        vm.stopPrank();
    }

    function testStakeReactivatesInactive() public {
        _stake(alice, 100e18);
        vm.warp(vm.getBlockTimestamp() + 270 days);
        st.markInactive(alice);
        _stake(alice, 1e18);
        assertEq(st.totalActive(), 101e18);
        assertEq(_active(alice), 101e18);
    }

    function testInactiveCanUnlockAndWithdraw() public {
        _stake(alice, 100e18);
        vm.warp(vm.getBlockTimestamp() + 270 days);
        st.markInactive(alice);
        vm.startPrank(alice);
        st.startUnlock();
        assertEq(st.totalActive(), 0);
        vm.warp(vm.getBlockTimestamp() + WEEK);
        st.withdraw();
        vm.stopPrank();
        assertEq(token.balanceOf(alice), 1000e18);
        assertEq(st.totalLocked(), 0);
    }

    function testInactiveUnlockCancelBecomesActive() public {
        _stake(alice, 100e18);
        vm.warp(vm.getBlockTimestamp() + 270 days);
        st.markInactive(alice);
        vm.startPrank(alice);
        st.startUnlock();
        st.cancelUnlock();
        vm.stopPrank();
        assertEq(st.totalActive(), 100e18);
    }

    // ------------------------------------------------------------------
    // Nominations and backing
    // ------------------------------------------------------------------

    function testProposeRequiresActiveStake() public {
        vm.prank(alice);
        vm.expectRevert(TaggrStake.NotActive.selector);
        st.proposeController(nominee);

        _stake(alice, 1);
        vm.prank(alice);
        vm.expectRevert(TaggrStake.ZeroNominee.selector);
        st.proposeController(address(0));

        uint256 id = _propose(alice, nominee);
        assertEq(id, 1);
        assertTrue(st.isLive(id));
        assertEq(_weight(id), 0);
    }

    function testBackingWeightFollowsStake() public {
        _stake(alice, 100e18);
        _stake(bob, 50e18);
        _age();
        uint256 a = _propose(alice, nominee);
        uint256 b = _propose(bob, carol);

        _back(alice, a);
        assertEq(_weight(a), 100e18);
        assertEq(st.backingOf(alice), a);

        // New stake clears the backing; the larger stake has to age again.
        _stake(alice, 10e18);
        assertEq(_weight(a), 0);
        assertEq(st.backingOf(alice), 0);
        _age();

        _back(alice, b);
        assertEq(_weight(a), 0);
        assertEq(_weight(b), 110e18);

        vm.prank(alice);
        st.unback();
        assertEq(_weight(b), 0);
        assertEq(st.backingOf(alice), 0);
    }

    function testBackRevertsOnSameDeadOrInactive() public {
        _stake(alice, 1e18);
        _age();
        uint256 id = _propose(alice, nominee);
        _back(alice, id);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.AlreadyBacking.selector, id));
        st.back(id);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.NominationNotLive.selector, 99));
        st.back(99);

        vm.prank(bob);
        vm.expectRevert(TaggrStake.NotActive.selector);
        st.back(id);
    }

    function testBackRequiresAgedStake() public {
        _stake(alice, 1e18);
        uint256 id = _propose(alice, nominee);
        uint256 availableAt = vm.getBlockTimestamp() + 30 days;
        assertEq(st.activeSince(alice) + 30 days, availableAt);

        vm.warp(availableAt - 1);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.StakeTooYoung.selector, availableAt));
        st.back(id);

        vm.warp(availableAt);
        _back(alice, id);
        assertEq(_weight(id), 1e18);
    }

    function testCancelUnlockAndReactivationResetAge() public {
        _stake(alice, 1e18);
        _stake(bob, 1e18);
        uint256 id = _propose(alice, nominee);
        _age();

        vm.prank(alice);
        st.startUnlock();
        vm.prank(alice);
        st.cancelUnlock();
        assertEq(st.activeSince(alice), vm.getBlockTimestamp());
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.StakeTooYoung.selector, vm.getBlockTimestamp() + 30 days));
        st.back(id);

        vm.warp(vm.getBlockTimestamp() + 270 days);
        st.markInactive(bob);
        vm.prank(bob);
        st.heartbeat();
        assertEq(st.activeSince(bob), vm.getBlockTimestamp());
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.StakeTooYoung.selector, vm.getBlockTimestamp() + 30 days));
        st.back(id);
    }

    function testUnbackWithoutBackingReverts() public {
        _stake(alice, 1e18);
        vm.prank(alice);
        vm.expectRevert(TaggrStake.NoLiveBacking.selector);
        st.unback();
    }

    function testUnlockAndInactivityRemoveWeight() public {
        _stake(alice, 100e18);
        _stake(bob, 50e18);
        _age();
        uint256 id = _propose(alice, nominee);
        _back(alice, id);
        _back(bob, id);
        assertEq(_weight(id), 150e18);

        vm.prank(alice);
        st.startUnlock();
        assertEq(_weight(id), 50e18);

        vm.prank(alice);
        st.cancelUnlock();
        assertEq(_weight(id), 50e18); // backing is not restored

        vm.warp(vm.getBlockTimestamp() + 270 days);
        st.markInactive(bob);
        assertEq(_weight(id), 0);
    }

    // ------------------------------------------------------------------
    // Handover
    // ------------------------------------------------------------------

    function testHandOverRespectsDelay() public {
        _handOverToStake();
        _stake(alice, 100e18);
        _age();
        uint256 id = _propose(alice, nominee);
        _back(alice, id);
        uint256 availableAt = vm.getBlockTimestamp() + 30 days;
        vm.warp(availableAt - 1);
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.HandoverDelayNotElapsed.selector, availableAt));
        st.handOverController(id);
        vm.warp(availableAt);
        st.handOverController(id);
        assertEq(token.pendingController(), nominee);
    }

    function testHandOverThresholdBoundary() public {
        _handOverToStake();
        _stake(alice, 66e18);
        _stake(bob, 34e18 + 1);
        _age();
        uint256 id = _propose(alice, nominee);
        _back(alice, id);
        vm.warp(vm.getBlockTimestamp() + 30 days);

        vm.expectRevert(abi.encodeWithSelector(TaggrStake.InsufficientApproval.selector, 66e18, 100e18 + 1));
        st.handOverController(id);

        // Unlocking stake leaves the denominator: 66 / 100 passes.
        vm.prank(bob);
        st.startUnlock();
        _stake(carol, 34e18);
        st.handOverController(id);
        assertEq(token.pendingController(), nominee);
    }

    function testHandOverNeedsNonzeroWeight() public {
        _handOverToStake();
        _stake(alice, 1e18);
        uint256 id = _propose(alice, nominee);
        vm.prank(alice);
        st.startUnlock();
        assertEq(st.totalActive(), 0);
        vm.warp(vm.getBlockTimestamp() + 30 days);
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.InsufficientApproval.selector, 0, 0));
        st.handOverController(id);
    }

    function testHandOverVoidsAllNominations() public {
        _handOverToStake();
        _stake(alice, 100e18);
        _stake(bob, 1e18);
        _age();
        uint256 a = _propose(alice, nominee);
        uint256 b = _propose(bob, carol);
        _back(alice, a);
        _back(bob, b);
        vm.warp(vm.getBlockTimestamp() + 30 days);
        st.handOverController(a);

        assertFalse(st.isLive(a));
        assertFalse(st.isLive(b));
        assertEq(st.backingOf(alice), 0);
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.NominationNotLive.selector, a));
        st.handOverController(a);

        // Dead backings are ignored by later stake/unlock accounting.
        _stake(alice, 1e18);
        vm.prank(bob);
        st.startUnlock();
        assertEq(st.totalActive(), 101e18);
    }

    function testHandOverRevertsWhenNotController() public {
        _stake(alice, 100e18);
        _age();
        uint256 id = _propose(alice, nominee);
        _back(alice, id);
        vm.warp(vm.getBlockTimestamp() + 30 days);
        vm.expectRevert(TaggrToken.NotController.selector);
        st.handOverController(id);
        assertEq(st.epoch(), 0);
        assertTrue(st.isLive(id));
    }

    /// Borrowed or freshly bought stake cannot pass an old nomination in one transaction.
    function testFlashStakeCannotPassHandover() public {
        address eve = makeAddr("eve");
        _stake(alice, 100e18);
        _handOverToStake();
        _fund(eve, 1);
        _stake(eve, 1);
        uint256 id = _propose(eve, eve);
        vm.warp(vm.getBlockTimestamp() + 30 days);

        // One transaction: eve gets 300 tokens, stakes and tries to back.
        _fund(eve, 300e18);
        _stake(eve, 300e18);
        vm.prank(eve);
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.StakeTooYoung.selector, vm.getBlockTimestamp() + 30 days));
        st.back(id);
        assertEq(_weight(id), 0);
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.InsufficientApproval.selector, 0, 400e18 + 1));
        st.handOverController(id);
        assertEq(token.controller(), address(st));
    }

    function testFullHandoverFlow() public {
        _stake(alice, 100e18);
        _age();
        _handOverToStake();

        uint256 id = _propose(alice, nominee);
        _back(alice, id);
        vm.warp(vm.getBlockTimestamp() + 30 days);
        st.handOverController(id);

        vm.prank(nominee);
        token.acceptController();
        assertEq(token.controller(), nominee);

        // The stake contract has lost its path; staking keeps working.
        uint256 next = _propose(alice, carol);
        _back(alice, next);
        vm.warp(vm.getBlockTimestamp() + 30 days);
        vm.expectRevert(TaggrToken.NotController.selector);
        st.handOverController(next);

        vm.prank(alice);
        st.startUnlock();
        vm.warp(vm.getBlockTimestamp() + WEEK);
        vm.prank(alice);
        st.withdraw();
        assertEq(token.balanceOf(alice), 1000e18);
    }

    /// Hands control from the stake contract to `nominee` with alice's stake.
    function _handOverFromStake() internal {
        _handOverToStake();
        _age();
        uint256 id = _propose(alice, nominee);
        _back(alice, id);
        vm.warp(vm.getBlockTimestamp() + 30 days);
        st.handOverController(id);
    }

    function testNotReleasedBeforeEverController() public {
        _stake(alice, 100e18);
        assertFalse(st.released());
        vm.prank(alice);
        vm.expectRevert(TaggrStake.NotUnlocking.selector);
        st.withdraw();
    }

    function testNotReleasedWhileController() public {
        _stake(alice, 100e18);
        _handOverToStake();
        assertTrue(st.wasController());
        assertFalse(st.released());
        vm.prank(alice);
        vm.expectRevert(TaggrStake.NotUnlocking.selector);
        st.withdraw();
    }

    function testNotReleasedWhileHandoverPending() public {
        _stake(alice, 100e18);
        _handOverFromStake();
        assertEq(token.controller(), address(st));
        assertFalse(st.released());
        assertEq(_active(alice), 100e18);
        vm.prank(alice);
        vm.expectRevert(TaggrStake.NotUnlocking.selector);
        st.withdraw();
    }

    function testReleaseAllowsImmediateWithdrawFromEveryState() public {
        _stake(alice, 100e18, 90 days); // ends active and backing
        _stake(bob, 200e18, 90 days); // ends unlocking
        _stake(carol, 300e18, 90 days); // ends inactive
        _handOverToStake();
        _age();
        uint256 id = _propose(alice, nominee);
        _back(alice, id);
        _back(bob, id);
        _back(carol, id);
        vm.warp(vm.getBlockTimestamp() + 30 days);
        st.handOverController(id);

        vm.warp(vm.getBlockTimestamp() + 270 days);
        st.markInactive(carol);
        vm.prank(bob);
        st.startUnlock();
        uint256 next = _propose(alice, bob);
        _back(alice, next);

        vm.prank(nominee);
        token.acceptController();
        assertTrue(st.released());
        assertEq(_active(alice), 0);

        vm.prank(alice);
        st.withdraw();
        vm.prank(bob);
        st.withdraw();
        vm.prank(carol);
        st.withdraw();
        assertEq(token.balanceOf(alice), 1000e18);
        assertEq(token.balanceOf(bob), 1000e18);
        assertEq(token.balanceOf(carol), 1000e18);
        assertEq(st.totalLocked(), 0);
        assertEq(st.totalActive(), 0);
        assertEq(token.balanceOf(address(st)), 0);
    }

    function testReleasedRejectsStakeAndEmptyWithdraw() public {
        _stake(alice, 100e18);
        _handOverFromStake();
        vm.prank(nominee);
        token.acceptController();

        vm.prank(bob);
        vm.expectRevert(TaggrStake.Released.selector);
        st.stake(1e18, WEEK);
        vm.prank(bob);
        vm.expectRevert(TaggrStake.NotStaked.selector);
        st.withdraw();
    }

    function testAcceptTokenControllerVoidsEarlierNominations() public {
        _stake(alice, 100e18);
        _age();
        uint256 early = _propose(alice, nominee);
        _back(alice, early);
        vm.warp(vm.getBlockTimestamp() + 30 days);

        _handOverToStake();
        assertFalse(st.isLive(early));
        assertEq(st.backingOf(alice), 0);
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.NominationNotLive.selector, early));
        st.handOverController(early);

        uint256 id = _propose(alice, nominee);
        _back(alice, id);
        uint256 availableAt = vm.getBlockTimestamp() + 30 days;
        vm.expectRevert(abi.encodeWithSelector(TaggrStake.HandoverDelayNotElapsed.selector, availableAt));
        st.handOverController(id);
        vm.warp(availableAt);
        st.handOverController(id);
        assertEq(token.pendingController(), nominee);
    }

    function testAcceptTokenControllerWithoutNominationReverts() public {
        vm.expectRevert(TaggrToken.NotPendingController.selector);
        st.acceptTokenController();
    }
}

/// Random sequences of staker actions for the accounting invariants.
contract StakeHandler is Test {
    TaggrToken internal token;
    TaggrStake internal st;
    address[] public actors;

    constructor(TaggrToken token_, TaggrStake st_, address minter) {
        token = token_;
        st = st_;
        for (uint256 i = 0; i < 4; ++i) {
            address a = address(uint160(0x1000 + i));
            actors.push(a);
            vm.prank(minter);
            token.mint(a, 1000e18);
            vm.prank(a);
            token.approve(address(st), type(uint256).max);
        }
    }

    function actorCount() external view returns (uint256) {
        return actors.length;
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    function stake(uint256 seed, uint256 amount, uint256 delay) external {
        address a = _actor(seed);
        amount = bound(amount, 1, 50e18);
        delay = bound(delay, st.withdrawalDelayOf(a) < 7 days ? 7 days : st.withdrawalDelayOf(a), 90 days);
        if (token.balanceOf(a) < amount || st.unlockStartedAt(a) != 0) return;
        vm.prank(a);
        st.stake(amount, delay);
    }

    function startUnlock(uint256 seed) external {
        vm.prank(_actor(seed));
        try st.startUnlock() {} catch {}
    }

    function cancelUnlock(uint256 seed) external {
        vm.prank(_actor(seed));
        try st.cancelUnlock() {} catch {}
    }

    function withdraw(uint256 seed) external {
        vm.prank(_actor(seed));
        try st.withdraw() {} catch {}
    }

    function heartbeat(uint256 seed) external {
        vm.prank(_actor(seed));
        try st.heartbeat() {} catch {}
    }

    function markInactive(uint256 seed) external {
        try st.markInactive(_actor(seed)) {} catch {}
    }

    function propose(uint256 seed) external {
        vm.prank(_actor(seed));
        try st.proposeController(address(0xBEEF)) {} catch {}
    }

    function back(uint256 seed, uint256 id) external {
        uint256 count = st.nominationCount();
        if (count == 0) return;
        vm.prank(_actor(seed));
        try st.back(bound(id, 1, count)) {} catch {}
    }

    function unback(uint256 seed) external {
        vm.prank(_actor(seed));
        try st.unback() {} catch {}
    }

    function handOver(uint256 id) external {
        uint256 count = st.nominationCount();
        if (count == 0) return;
        try st.handOverController(bound(id, 1, count)) {} catch {}
    }

    function warp(uint256 secs) external {
        vm.warp(vm.getBlockTimestamp() + bound(secs, 0, 120 days));
    }
}

contract TaggrStakeInvariantTest is Test {
    TaggrToken internal token;
    TaggrStake internal st;
    StakeHandler internal handler;

    function setUp() public {
        address minter = makeAddr("minter");
        token = new TaggrToken(minter, minter);
        st = new TaggrStake(token);
        // The stake contract is controller, so handovers really execute; the
        // nominee never accepts, so it stays controller.
        vm.prank(minter);
        token.nominateController(address(st));
        st.acceptTokenController();
        handler = new StakeHandler(token, st, minter);
        targetContract(address(handler));
    }

    function invariant_Accounting() public view {
        uint256 locked;
        uint256 active;
        uint256 n = handler.actorCount();
        for (uint256 i = 0; i < n; ++i) {
            address a = handler.actors(i);
            (uint256 amount,) = st.stakeOf(a);
            active += amount;
            locked += token.balanceOf(a) < 1000e18 ? 1000e18 - token.balanceOf(a) : 0;
        }
        assertEq(st.totalActive(), active, "totalActive");
        assertEq(st.totalLocked(), locked, "totalLocked");
        assertEq(token.balanceOf(address(st)), st.totalLocked(), "balance");
    }

    function invariant_LiveWeights() public view {
        uint256 count = st.nominationCount();
        uint256 n = handler.actorCount();
        for (uint256 id = 1; id <= count; ++id) {
            if (!st.isLive(id)) continue;
            uint256 sum;
            for (uint256 i = 0; i < n; ++i) {
                address a = handler.actors(i);
                if (st.backingOf(a) == id) {
                    (uint256 amount,) = st.stakeOf(a);
                    sum += amount;
                }
            }
            (,,, uint256 w) = st.nominations(id);
            assertEq(w, sum, "weight");
        }
    }
}
