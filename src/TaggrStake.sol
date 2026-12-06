// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.37;

import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {TaggrToken} from "./TaggrToken.sol";

/// @title TAGGR stake
/// @notice Holds L1 stake that counts as Taggr voting power and, once it is
///         the token controller, lets stakers elect the next controller.
/// @dev Immutable; every parameter is a constant. Each staker is in exactly
///      one state: none, Active, Unlocking or Inactive. Only Active stake
///      counts (`stakeOf`, `totalActive`) and only Active stakers can propose
///      or back nominations, and only stake active for `HANDOVER_DELAY` can
///      back one, so borrowed or freshly bought tokens cannot decide a
///      handover. Nominations are concurrent; the first one that
///      passes hands the controller role over and bumps `epoch`, which voids
///      every open nomination. All operations are O(1): a backing that points
///      to a dead nomination is simply ignored. Once this contract has been
///      the controller and a nominee has accepted the role from it, the stake
///      is released: everyone may withdraw at once, staking stops and
///      `stakeOf` reports nothing, so stakers can move to the successor.
contract TaggrStake {
    using SafeERC20 for TaggrToken;

    /// @notice Shortest delay a staker may choose from `startUnlock` to `withdraw`.
    uint256 public constant MIN_WITHDRAWAL_DELAY = 7 days;

    /// @notice Longest delay a staker may choose from `startUnlock` to `withdraw`.
    uint256 public constant MAX_WITHDRAWAL_DELAY = 90 days;

    /// @notice Inactivity after which anyone may mark Active stake as Inactive.
    uint256 public constant INACTIVITY_PERIOD = 270 days;

    /// @notice Minimum nomination age before `handOverController`.
    uint256 public constant HANDOVER_DELAY = 30 days;

    /// @notice Share of active stake (in percent) a nomination needs to pass.
    uint256 public constant HANDOVER_APPROVAL_PERCENT = 66;

    struct Staker {
        uint256 amount;
        uint256 withdrawalDelay;
        uint256 unlockStartedAt; // nonzero while Unlocking
        uint256 lastActiveAt;
        uint256 activeSince; // start of the current Active period; reset by every stake
        bool inactive;
        uint256 backing; // nomination id, 0 = none; ignored once the nomination is dead
    }

    struct Nomination {
        address nominee;
        uint256 openedAt;
        uint256 epoch;
        uint256 weight;
    }

    TaggrToken public immutable token;

    /// @notice Set once this contract has accepted the controller role.
    bool public wasController;

    /// @notice Bumped by every handover; nominations of older epochs are dead.
    uint256 public epoch;

    /// @notice Number of nominations ever opened; ids are 1..nominationCount.
    uint256 public nominationCount;

    /// @notice All stake not yet withdrawn.
    uint256 public totalLocked;

    /// @notice Stake that is neither unlocking nor inactive; the threshold denominator.
    uint256 public totalActive;

    mapping(uint256 id => Nomination) public nominations;
    mapping(address staker => Staker) private _stakers;

    event Staked(address indexed staker, uint256 amount, uint256 withdrawalDelay);
    event UnlockStarted(address indexed staker, uint256 amount);
    event UnlockCancelled(address indexed staker);
    event Withdrawn(address indexed staker, uint256 amount);
    event MarkedInactive(address indexed staker);
    event Reactivated(address indexed staker);
    event ControllerProposed(uint256 indexed id, address indexed proposer, address indexed nominee);
    event Backed(address indexed staker, uint256 indexed id);
    event Unbacked(address indexed staker, uint256 indexed id);
    event ControllerHandedOver(uint256 indexed id, address indexed nominee);

    error ZeroAmount();
    error ZeroNominee();
    error InvalidWithdrawalDelay(uint256 delay);
    error WithdrawalDelayDecrease(uint256 provided, uint256 current);
    error NotStaked();
    error NotActive();
    error Unlocking();
    error NotUnlocking();
    error WithdrawalDelayNotElapsed(uint256 availableAt);
    error StillActive(uint256 inactiveAt);
    error NominationNotLive(uint256 id);
    error StakeTooYoung(uint256 availableAt);
    error AlreadyBacking(uint256 id);
    error NoLiveBacking();
    error HandoverDelayNotElapsed(uint256 availableAt);
    error InsufficientApproval(uint256 weight, uint256 totalActive);
    error Released();

    constructor(TaggrToken token_) {
        token = token_;
    }

    // ------------------------------------------------------------------
    // Staking
    // ------------------------------------------------------------------

    /// @notice Locks `amount` tokens (requires an allowance). The first stake
    ///         sets the withdrawal delay; later stakes must pass a delay at
    ///         least as long and raise it if longer, so it never decreases
    ///         while staked. Reactivates inactive stake. Clears the
    ///         caller's backing: new stake has to age before it can back.
    function stake(uint256 amount, uint256 withdrawalDelay) external {
        if (amount == 0) revert ZeroAmount();
        if (released()) revert Released();
        if (withdrawalDelay < MIN_WITHDRAWAL_DELAY || withdrawalDelay > MAX_WITHDRAWAL_DELAY) {
            revert InvalidWithdrawalDelay(withdrawalDelay);
        }
        Staker storage s = _stakers[msg.sender];
        if (s.unlockStartedAt != 0) revert Unlocking();
        if (withdrawalDelay < s.withdrawalDelay) revert WithdrawalDelayDecrease(withdrawalDelay, s.withdrawalDelay);

        s.withdrawalDelay = withdrawalDelay;
        if (s.inactive) _reactivate(s);
        _clearBacking(msg.sender, s);
        s.amount += amount;
        s.lastActiveAt = block.timestamp;
        s.activeSince = block.timestamp;
        totalLocked += amount;
        totalActive += amount;

        emit Staked(msg.sender, amount, withdrawalDelay);
        token.safeTransferFrom(msg.sender, address(this), amount);
    }

    /// @notice Starts the withdrawal delay for the whole balance. The stake
    ///         stops being active and loses its backing.
    function startUnlock() external {
        Staker storage s = _stakers[msg.sender];
        if (s.amount == 0) revert NotStaked();
        if (s.unlockStartedAt != 0) revert Unlocking();
        if (s.inactive) {
            s.inactive = false;
        } else {
            totalActive -= s.amount;
            _clearBacking(msg.sender, s);
        }
        s.unlockStartedAt = block.timestamp;
        emit UnlockStarted(msg.sender, s.amount);
    }

    /// @notice Cancels a pending unlock; the stake is active again (unbacked).
    function cancelUnlock() external {
        Staker storage s = _stakers[msg.sender];
        if (s.unlockStartedAt == 0) revert NotUnlocking();
        s.unlockStartedAt = 0;
        s.lastActiveAt = block.timestamp;
        s.activeSince = block.timestamp;
        totalActive += s.amount;
        emit UnlockCancelled(msg.sender);
    }

    /// @notice Returns the whole balance once the withdrawal delay has passed,
    ///         or at once and from any state once the stake is released.
    ///         Does not depend on the controller role.
    function withdraw() external {
        Staker storage s = _stakers[msg.sender];
        if (released()) {
            if (s.amount == 0) revert NotStaked();
            if (_isActive(s)) {
                totalActive -= s.amount;
                _clearBacking(msg.sender, s);
            }
        } else {
            if (s.unlockStartedAt == 0) revert NotUnlocking();
            uint256 availableAt = s.unlockStartedAt + s.withdrawalDelay;
            // Delays are days long; validator timestamp skew of seconds is irrelevant.
            // forge-lint: disable-next-line(block-timestamp)
            if (block.timestamp < availableAt) revert WithdrawalDelayNotElapsed(availableAt);
        }
        uint256 amount = s.amount;
        delete _stakers[msg.sender];
        totalLocked -= amount;
        emit Withdrawn(msg.sender, amount);
        token.safeTransfer(msg.sender, amount);
    }

    // ------------------------------------------------------------------
    // Activity
    // ------------------------------------------------------------------

    /// @notice Refreshes the caller's activity and reactivates inactive stake.
    function heartbeat() external {
        Staker storage s = _stakers[msg.sender];
        if (s.amount == 0) revert NotStaked();
        if (s.unlockStartedAt != 0) revert Unlocking();
        if (s.inactive) _reactivate(s);
        s.lastActiveAt = block.timestamp;
    }

    /// @notice Marks the active stake of a staker inactive after
    ///         `INACTIVITY_PERIOD` without activity. Permissionless. The stake
    ///         leaves `totalActive` and its backing but stays withdrawable.
    function markInactive(address staker) external {
        Staker storage s = _stakers[staker];
        if (!_isActive(s)) revert NotActive();
        uint256 inactiveAt = s.lastActiveAt + INACTIVITY_PERIOD;
        // Delays are days long; validator timestamp skew of seconds is irrelevant.
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp < inactiveAt) revert StillActive(inactiveAt);
        s.inactive = true;
        totalActive -= s.amount;
        _clearBacking(staker, s);
        emit MarkedInactive(staker);
    }

    // ------------------------------------------------------------------
    // Controller handover
    // ------------------------------------------------------------------

    /// @notice Makes this contract the token controller once it has been
    ///         nominated on the token. Permissionless.
    function acceptTokenController() external {
        wasController = true;
        // Voids nominations opened before control: each one ages under control.
        epoch += 1;
        token.acceptController();
    }

    /// @notice Opens a nomination of `nominee` as the next token controller.
    ///         The caller must have active stake; it does not back it.
    function proposeController(address nominee) external returns (uint256 id) {
        if (nominee == address(0)) revert ZeroNominee();
        Staker storage s = _stakers[msg.sender];
        if (!_isActive(s)) revert NotActive();
        s.lastActiveAt = block.timestamp;
        id = ++nominationCount;
        nominations[id] = Nomination({nominee: nominee, openedAt: block.timestamp, epoch: epoch, weight: 0});
        emit ControllerProposed(id, msg.sender, nominee);
    }

    /// @notice Puts the caller's active stake behind a live nomination,
    ///         moving it from the caller's previous one. The stake must have
    ///         been active for `HANDOVER_DELAY`.
    function back(uint256 id) external {
        Staker storage s = _stakers[msg.sender];
        if (!_isActive(s)) revert NotActive();
        uint256 availableAt = s.activeSince + HANDOVER_DELAY;
        // Delays are days long; validator timestamp skew of seconds is irrelevant.
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp < availableAt) revert StakeTooYoung(availableAt);
        if (!_isLive(id)) revert NominationNotLive(id);
        if (s.backing == id) revert AlreadyBacking(id);
        _clearBacking(msg.sender, s);
        s.backing = id;
        s.lastActiveAt = block.timestamp;
        nominations[id].weight += s.amount;
        emit Backed(msg.sender, id);
    }

    /// @notice Withdraws the caller's support without unlocking.
    function unback() external {
        Staker storage s = _stakers[msg.sender];
        if (!_isLive(s.backing)) revert NoLiveBacking();
        _clearBacking(msg.sender, s);
        s.lastActiveAt = block.timestamp;
    }

    /// @notice Hands the token controller role to a passed nomination's
    ///         nominee. Permissionless. Voids every open nomination. The
    ///         nominee still has to call `token.acceptController()`.
    function handOverController(uint256 id) external {
        if (!_isLive(id)) revert NominationNotLive(id);
        Nomination storage n = nominations[id];
        uint256 availableAt = n.openedAt + HANDOVER_DELAY;
        // Delays are days long; validator timestamp skew of seconds is irrelevant.
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp < availableAt) revert HandoverDelayNotElapsed(availableAt);
        if (n.weight == 0 || n.weight * 100 < HANDOVER_APPROVAL_PERCENT * totalActive) {
            revert InsufficientApproval(n.weight, totalActive);
        }
        epoch += 1;
        emit ControllerHandedOver(id, n.nominee);
        // Reverts with NotController unless this contract is the token controller.
        token.nominateController(n.nominee);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @notice True once this contract has been the controller and a nominee
    ///         has accepted the role from it: withdrawals need no delay,
    ///         staking stops and `stakeOf` reports zero.
    function released() public view returns (bool) {
        return wasController && token.controller() != address(this);
    }

    /// @notice Active stake (zero while unlocking, inactive or released) and
    ///         withdrawal delay of `staker`; read by the Taggr sync.
    function stakeOf(address staker) external view returns (uint256 activeAmount, uint256 withdrawalDelay) {
        return _stakeOf(staker, released());
    }

    /// @notice Batched `stakeOf`.
    function stakeOf(address[] calldata stakers)
        external
        view
        returns (uint256[] memory activeAmounts, uint256[] memory withdrawalDelays)
    {
        bool isReleased = released();
        activeAmounts = new uint256[](stakers.length);
        withdrawalDelays = new uint256[](stakers.length);
        for (uint256 i = 0; i < stakers.length; ++i) {
            (activeAmounts[i], withdrawalDelays[i]) = _stakeOf(stakers[i], isReleased);
        }
    }

    function withdrawalDelayOf(address staker) external view returns (uint256) {
        return _stakers[staker].withdrawalDelay;
    }

    function unlockStartedAt(address staker) external view returns (uint256) {
        return _stakers[staker].unlockStartedAt;
    }

    function lastActiveAt(address staker) external view returns (uint256) {
        return _stakers[staker].lastActiveAt;
    }

    /// @notice Start of the staker's current Active period; it can back a
    ///         nomination from `activeSince + HANDOVER_DELAY`.
    function activeSince(address staker) external view returns (uint256) {
        return _stakers[staker].activeSince;
    }

    /// @notice The live nomination `staker` backs, or 0.
    function backingOf(address staker) external view returns (uint256) {
        uint256 id = _stakers[staker].backing;
        return _isLive(id) ? id : 0;
    }

    function isLive(uint256 id) external view returns (bool) {
        return _isLive(id);
    }

    // ------------------------------------------------------------------
    // Internals
    // ------------------------------------------------------------------

    function _stakeOf(address staker, bool isReleased) private view returns (uint256, uint256) {
        Staker storage s = _stakers[staker];
        return (_isActive(s) && !isReleased ? s.amount : 0, s.withdrawalDelay);
    }

    function _isLive(uint256 id) private view returns (bool) {
        return id != 0 && id <= nominationCount && nominations[id].epoch == epoch;
    }

    function _isActive(Staker storage s) private view returns (bool) {
        return s.amount != 0 && s.unlockStartedAt == 0 && !s.inactive;
    }

    function _reactivate(Staker storage s) private {
        s.inactive = false;
        s.activeSince = block.timestamp;
        totalActive += s.amount;
        emit Reactivated(msg.sender);
    }

    function _clearBacking(address staker, Staker storage s) private {
        uint256 id = s.backing;
        if (id == 0) return;
        // A dead backing carries no weight; clearing it is not an observable change.
        // forge-lint: disable-next-line(missing-events-access-control)
        s.backing = 0;
        if (_isLive(id)) {
            // Covered by the Unbacked event below.
            // forge-lint: disable-next-line(missing-events-access-control)
            nominations[id].weight -= s.amount;
            emit Unbacked(staker, id);
        }
    }
}
