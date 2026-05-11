// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

contract TokenVesting is Ownable {
    using SafeERC20 for IERC20;

    struct VestingSchedule {
        uint256 totalAmount;
        uint256 released;
        uint256 startTime;
        uint256 duration;
        uint256 cliff;
        bool    revoked;
    }

    IERC20 public token;

    uint256 public constant VESTING_DURATION = 365 days;
    uint256 public constant CLIFF_DURATION   = 0;

    mapping(address => VestingSchedule) public schedules;
    address[] public beneficiaries;

    event ScheduleCreated(address indexed beneficiary, uint256 amount, uint256 startTime);
    event TokensReleased(address indexed beneficiary, uint256 amount);
    event ScheduleRevoked(address indexed beneficiary, uint256 unvestedReturned);

    constructor(address _token) Ownable(msg.sender) {
        if (_token != address(0)) {
            token = IERC20(_token);
        }
    }

    function setToken(address _token) external onlyOwner {
        require(address(token) == address(0), "Already set");
        require(_token != address(0), "Zero token");
        token = IERC20(_token);
    }

    function createSchedule(
        address beneficiary,
        uint256 amount,
        uint256 startTime
    ) external onlyOwner {
        require(beneficiary != address(0), "Zero beneficiary");
        require(amount > 0, "Zero amount");
        require(schedules[beneficiary].totalAmount == 0, "Schedule exists");
        require(token.balanceOf(address(this)) >= _totalAllocated() + amount, "Insufficient balance");

        uint256 start = startTime == 0 ? block.timestamp : startTime;

        schedules[beneficiary] = VestingSchedule({
            totalAmount: amount,
            released:    0,
            startTime:   start,
            duration:    VESTING_DURATION,
            cliff:       CLIFF_DURATION,
            revoked:     false
        });

        beneficiaries.push(beneficiary);
        emit ScheduleCreated(beneficiary, amount, start);
    }

    function revoke(address beneficiary) external onlyOwner {
        VestingSchedule storage schedule = schedules[beneficiary];
        require(schedule.totalAmount > 0, "No schedule");
        require(!schedule.revoked, "Already revoked");

        uint256 vestedAmt = _vestedAmount(schedule);
        uint256 unvested  = schedule.totalAmount - vestedAmt;

        schedule.revoked = true;

        if (unvested > 0) {
            token.safeTransfer(owner(), unvested);
        }

        emit ScheduleRevoked(beneficiary, unvested);
    }

    function release() external {
        VestingSchedule storage schedule = schedules[msg.sender];
        require(schedule.totalAmount > 0, "No schedule");
        require(!schedule.revoked, "Schedule revoked");

        uint256 amount = _vestedAmount(schedule) - schedule.released;
        require(amount > 0, "Nothing to release");

        schedule.released += amount;
        token.safeTransfer(msg.sender, amount);

        emit TokensReleased(msg.sender, amount);
    }

    function releasable(address beneficiary) external view returns (uint256) {
        VestingSchedule storage schedule = schedules[beneficiary];
        if (schedule.totalAmount == 0 || schedule.revoked) return 0;
        return _vestedAmount(schedule) - schedule.released;
    }

    function vested(address beneficiary) external view returns (uint256) {
        VestingSchedule storage schedule = schedules[beneficiary];
        if (schedule.totalAmount == 0) return 0;
        return _vestedAmount(schedule);
    }

    function beneficiaryCount() external view returns (uint256) {
        return beneficiaries.length;
    }

    function _vestedAmount(VestingSchedule storage schedule)
        internal
        view
        returns (uint256)
    {
        uint256 cliffEnd = schedule.startTime + schedule.cliff;
        if (block.timestamp < cliffEnd) return 0;

        uint256 elapsed = block.timestamp - schedule.startTime;
        if (elapsed >= schedule.duration) return schedule.totalAmount;

        return (schedule.totalAmount * elapsed) / schedule.duration;
    }

    function _totalAllocated() internal view returns (uint256 total) {
        for (uint256 i = 0; i < beneficiaries.length; i++) {
            total += schedules[beneficiaries[i]].totalAmount;
        }
    }
}