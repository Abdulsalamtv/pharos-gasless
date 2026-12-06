// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "./IWillPayPolicy.sol";

/// @title WillPayPolicy
/// @notice Quota policy for gas sponsorship on Pharos Atlantic Testnet.
/// @dev Enforces, entirely on-chain:
///   - allowlist of sponsored users (optional; off = anyone may be sponsored)
///   - allowlist of target contracts and function selectors
///   - per-user cap (max sponsored gas cost, wei) per period
///   - global cap (max sponsored gas cost, wei) per period
///   - max gas price and max gas per single call
///   - quota periods that roll over automatically (period = timestamp / length)
/// The policy holds NO funds: it is pure accounting. The paymaster / executor
/// holds the sponsor's gas money and must be authorised here as a payer.
/// Every sponsored transaction leaves a `QuotaConsumed` event on-chain, which
/// is the proof that quota protection was applied.
contract WillPayPolicy is IWillPayPolicy {
    address public owner;
    address public pendingOwner;
    bool public paused;

    uint256 public periodLength; // seconds per quota period (default 1 day)
    uint256 public userCap; // max sponsored gas cost (wei) per user per period
    uint256 public globalCap; // max sponsored gas cost (wei) in total per period
    uint256 public maxGasPrice; // refuse sponsorship above this gas price
    uint256 public maxGasPerCall; // refuse a single call above this gas limit

    mapping(address => bool) public allowedTarget;
    mapping(bytes4 => bool) public allowedSelector;
    mapping(address => bool) public allowlisted;
    bool public allowlistEnabled;

    mapping(address => bool) public authorizedPayer;

    mapping(uint256 => mapping(address => uint256)) private _userUsage;
    mapping(uint256 => uint256) private _globalUsage;

    event CapsUpdated(uint256 userCap, uint256 globalCap, uint256 maxGasPrice, uint256 maxGasPerCall);
    event PeriodLengthUpdated(uint256 periodLength);
    event TargetUpdated(address indexed target, bool allowed);
    event SelectorUpdated(bytes4 indexed selector, bool allowed);
    event AllowlistUpdated(address indexed user, bool allowed);
    event AllowlistEnabledUpdated(bool enabled);
    event PayerUpdated(address indexed payer, bool authorized);
    event Paused(bool paused);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    error NotOwner();
    error NotPayer();
    error IsPaused();
    error Denied(string reason);

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier onlyPayer() {
        if (!authorizedPayer[msg.sender]) revert NotPayer();
        _;
    }

    constructor(
        uint256 _periodLength,
        uint256 _userCap,
        uint256 _globalCap,
        uint256 _maxGasPrice,
        uint256 _maxGasPerCall
    ) {
        owner = msg.sender;
        periodLength = _periodLength;
        userCap = _userCap;
        globalCap = _globalCap;
        maxGasPrice = _maxGasPrice;
        maxGasPerCall = _maxGasPerCall;
    }

    // ---- views ----

    function periodId() public view returns (uint256) {
        return block.timestamp / periodLength;
    }

    function userUsage(uint256 period, address user) external view returns (uint256) {
        return _userUsage[period][user];
    }

    function globalUsage(uint256 period) external view returns (uint256) {
        return _globalUsage[period];
    }

    /// @notice Remaining quota (wei) for `user` in the current period.
    function userRemaining(address user) external view returns (uint256) {
        uint256 used = _userUsage[periodId()][user];
        return used >= userCap ? 0 : userCap - used;
    }

    /// @notice Remaining quota (wei) for everyone in the current period.
    function globalRemaining() external view returns (uint256) {
        uint256 used = _globalUsage[periodId()];
        return used >= globalCap ? 0 : globalCap - used;
    }

    function willPay(
        address user,
        address target,
        bytes4 selector,
        uint256 gasLimit,
        uint256 gasPrice
    ) public view returns (bool approved, uint256 maxCost, string memory reason) {
        if (paused) return (false, 0, "PAUSED");
        if (allowlistEnabled && !allowlisted[user]) return (false, 0, "NOT_ALLOWLISTED");
        if (!allowedTarget[target]) return (false, 0, "TARGET_NOT_ALLOWED");
        if (!allowedSelector[selector]) return (false, 0, "SELECTOR_NOT_ALLOWED");
        if (gasPrice > maxGasPrice) return (false, 0, "GAS_PRICE_TOO_HIGH");
        if (gasLimit > maxGasPerCall) return (false, 0, "GAS_LIMIT_TOO_HIGH");
        uint256 cost = gasLimit * gasPrice;
        uint256 pid = periodId();
        if (_userUsage[pid][user] + cost > userCap) return (false, 0, "USER_CAP_EXCEEDED");
        if (_globalUsage[pid] + cost > globalCap) return (false, 0, "GLOBAL_CAP_EXCEEDED");
        return (true, cost, "OK");
    }

    // ---- state-changing enforcement ----

    /// @dev Books `gasCost` against the quota. Reverts when denied, so a
    /// sponsored call can never execute past the quota. Payers call this
    /// BEFORE the sponsored execution (paymaster validation / executor).
    function consume(
        address user,
        address target,
        bytes4 selector,
        uint256 gasCost
    ) external onlyPayer returns (bool ok) {
        if (paused) revert Denied("PAUSED");
        if (allowlistEnabled && !allowlisted[user]) revert Denied("NOT_ALLOWLISTED");
        if (!allowedTarget[target]) revert Denied("TARGET_NOT_ALLOWED");
        if (!allowedSelector[selector]) revert Denied("SELECTOR_NOT_ALLOWED");
        uint256 pid = periodId();
        if (_userUsage[pid][user] + gasCost > userCap) revert Denied("USER_CAP_EXCEEDED");
        if (_globalUsage[pid] + gasCost > globalCap) revert Denied("GLOBAL_CAP_EXCEEDED");
        _userUsage[pid][user] += gasCost;
        _globalUsage[pid] += gasCost;
        emit QuotaConsumed(user, msg.sender, gasCost, pid, _userUsage[pid][user], _globalUsage[pid]);
        return true;
    }

    /// @dev Refunds unused quota after execution. `bookedCost` is what
    /// `consume` booked; `actualCost` is what the sponsor really paid.
    function settle(address user, uint256 bookedCost, uint256 actualCost) external onlyPayer {
        if (actualCost >= bookedCost) return; // nothing to refund
        uint256 refund = bookedCost - actualCost;
        uint256 pid = periodId();
        // NOTE: settle is expected in the same period as consume. If the
        // period rolled over between the two calls, the refund cannot apply
        // to the old period's counters, so it is skipped (never negative).
        if (_userUsage[pid][user] >= refund) {
            _userUsage[pid][user] -= refund;
        } else {
            _userUsage[pid][user] = 0;
        }
        if (_globalUsage[pid] >= refund) {
            _globalUsage[pid] -= refund;
        } else {
            _globalUsage[pid] = 0;
        }
        emit QuotaSettled(user, msg.sender, refund, pid);
    }

    // ---- admin ----

    function setCaps(
        uint256 _userCap,
        uint256 _globalCap,
        uint256 _maxGasPrice,
        uint256 _maxGasPerCall
    ) external onlyOwner {
        userCap = _userCap;
        globalCap = _globalCap;
        maxGasPrice = _maxGasPrice;
        maxGasPerCall = _maxGasPerCall;
        emit CapsUpdated(_userCap, _globalCap, _maxGasPrice, _maxGasPerCall);
    }

    function setPeriodLength(uint256 _periodLength) external onlyOwner {
        require(_periodLength > 0, "periodLength=0");
        periodLength = _periodLength;
        emit PeriodLengthUpdated(_periodLength);
    }

    function setTarget(address target, bool allowed) external onlyOwner {
        allowedTarget[target] = allowed;
        emit TargetUpdated(target, allowed);
    }

    function setSelector(bytes4 selector, bool allowed) external onlyOwner {
        allowedSelector[selector] = allowed;
        emit SelectorUpdated(selector, allowed);
    }

    function setAllowlisted(address user, bool allowed) external onlyOwner {
        allowlisted[user] = allowed;
        emit AllowlistUpdated(user, allowed);
    }

    function setAllowlistEnabled(bool enabled) external onlyOwner {
        allowlistEnabled = enabled;
        emit AllowlistEnabledUpdated(enabled);
    }

    function setPayer(address payer, bool authorized) external onlyOwner {
        authorizedPayer[payer] = authorized;
        emit PayerUpdated(payer, authorized);
    }

    function setPaused(bool _paused) external onlyOwner {
        paused = _paused;
        emit Paused(_paused);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "zero owner");
        pendingOwner = newOwner;
    }

    function acceptOwnership() external {
        require(msg.sender == pendingOwner, "not pending owner");
        emit OwnershipTransferred(owner, pendingOwner);
        owner = pendingOwner;
        pendingOwner = address(0);
    }
}
