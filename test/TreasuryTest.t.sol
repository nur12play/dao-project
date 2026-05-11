// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "@openzeppelin/contracts/governance/TimelockController.sol";
import "../src/GovernanceToken.sol";
import "../src/TokenVesting.sol";
import "../src/MyGovernor.sol";
import "../src/Treasury.sol";
import "../src/Box.sol";

contract TreasuryTest is Test {
    // ─── Contracts ────────────────────────────────────────────────────────────
    GovernanceToken    public token;
    TokenVesting       public vesting;
    TimelockController public timelock;
    MyGovernor         public governor;
    Treasury           public treasury;
    Box                public box;

    // ─── Actors ───────────────────────────────────────────────────────────────
    address public airdrop   = makeAddr("airdrop");
    address public liq       = makeAddr("liquidity");
    address public recipient = makeAddr("recipient");

    address public alice = makeAddr("alice");
    address public bob   = makeAddr("bob");

    // ─── Constants ────────────────────────────────────────────────────────────
    uint256 constant PROPOSAL_THRESHOLD = 10_000 * 1e18;
    uint256 constant TIMELOCK_DELAY     = 2 days;
    uint256 constant VOTING_DELAY       = 7200;
    uint256 constant VOTING_PERIOD      = 50400;

    // ─── Setup ────────────────────────────────────────────────────────────────
    function setUp() public {
        // 1. Vesting + Token
        vesting = new TokenVesting(address(0));
        token   = new GovernanceToken(address(vesting), address(this), airdrop, liq);
        vesting.setToken(address(token));

        // 2. Timelock
        address[] memory proposers = new address[](0);
        address[] memory executors = new address[](1);
        executors[0] = address(0);

        timelock = new TimelockController(
            TIMELOCK_DELAY, proposers, executors, address(this)
        );

        // 3. Governor
        governor = new MyGovernor(IVotes(address(token)), timelock, PROPOSAL_THRESHOLD);

        // 4. Grant roles
        timelock.grantRole(timelock.PROPOSER_ROLE(),  address(governor));
        timelock.grantRole(timelock.CANCELLER_ROLE(), address(governor));
        timelock.revokeRole(timelock.DEFAULT_ADMIN_ROLE(), address(this));

        // 5. Treasury — controlled by Timelock
        treasury = new Treasury(address(timelock));

        // 6. Box — owned by Timelock
        box = new Box(address(timelock));

        // 7. Fund treasury with ETH and tokens
        vm.deal(address(treasury), 10 ether);

        // Send some GOV tokens to treasury (this contract has 30% = treasury share)
        token.transfer(address(treasury), 50_000 * 1e18);

        // 8. Give alice tokens to vote & propose
        vm.prank(airdrop);
        token.transfer(alice, 200_000 * 1e18);

        vm.prank(alice);
        token.delegate(alice);

        vm.roll(block.number + 1);
    }

    // ─── Helpers ──────────────────────────────────────────────────────────────

    function _propose(
        address target,
        bytes memory data,
        string memory desc
    ) internal returns (uint256) {
        address[] memory targets   = new address[](1);
        uint256[] memory values    = new uint256[](1);
        bytes[]   memory calldatas = new bytes[](1);
        targets[0]   = target;
        calldatas[0] = data;

        vm.prank(alice);
        return governor.propose(targets, values, calldatas, desc);
    }

    function _passAndVote(uint256 proposalId) internal {
        vm.roll(block.number + VOTING_DELAY + 1);
        vm.prank(alice);
        governor.castVote(proposalId, 1);
        vm.roll(block.number + VOTING_PERIOD + 1);
    }

    function _queueAndExecute(
        address target,
        bytes memory data,
        string memory desc
    ) internal {
        address[] memory targets   = new address[](1);
        uint256[] memory values    = new uint256[](1);
        bytes[]   memory calldatas = new bytes[](1);
        targets[0]   = target;
        calldatas[0] = data;

        governor.queue(targets, values, calldatas, keccak256(bytes(desc)));
        vm.warp(block.timestamp + TIMELOCK_DELAY + 1);
        governor.execute(targets, values, calldatas, keccak256(bytes(desc)));
    }

    function _fullProposal(
        address target,
        bytes memory data,
        string memory desc
    ) internal {
        uint256 id = _propose(target, data, desc);
        _passAndVote(id);
        _queueAndExecute(target, data, desc);
    }

    // ══════════════════════════════════════════════════════════════════════════
    // TESTS
    // ══════════════════════════════════════════════════════════════════════════

    // ─── TEST 1: Treasury initial state ───────────────────────────────────────
    function test_TreasuryInitialState() public view {
        assertEq(treasury.ethBalance(), 10 ether);
        assertEq(treasury.tokenBalance(address(token)), 50_000 * 1e18);
        assertEq(treasury.feePercentage(), 100);
    }

    // ─── TEST 2: Only Timelock can call treasury directly ──────────────────────
    function test_OnlyTimelockCanTransferETH() public {
        vm.prank(alice);
        vm.expectRevert();
        treasury.transferETH(payable(alice), 1 ether);
    }

    // ─── TEST 3: Only Timelock can call Box.store() directly ──────────────────
    function test_OnlyTimelockCanCallBox() public {
        vm.prank(alice);
        vm.expectRevert();
        box.store(42);
    }

    // ─── TEST 4: END-TO-END — propose → vote → queue → execute → box.value==42
    function test_E2E_BoxStore42() public {
        bytes memory data = abi.encodeWithSelector(Box.store.selector, 42);
        string memory desc = "Store 42 in Box";

        assertEq(box.retrieve(), 0); // initial value

        _fullProposal(address(box), data, desc);

        assertEq(box.retrieve(), 42); // value changed via governance!
    }

    // ─── TEST 5: Governance transfers ETH from treasury ───────────────────────
    function test_E2E_TreasuryTransferETH() public {
        uint256 amount = 1 ether;
        uint256 balanceBefore = recipient.balance;

        bytes memory data = abi.encodeWithSelector(
            Treasury.transferETH.selector,
            payable(recipient),
            amount
        );

        _fullProposal(address(treasury), data, "Transfer 1 ETH to recipient");

        assertEq(recipient.balance, balanceBefore + amount);
        assertEq(treasury.ethBalance(), 9 ether);
    }

    // ─── TEST 6: Governance transfers ERC20 from treasury ─────────────────────
    function test_E2E_TreasuryTransferERC20() public {
        uint256 amount = 10_000 * 1e18;
        uint256 balanceBefore = token.balanceOf(recipient);

        bytes memory data = abi.encodeWithSelector(
            Treasury.transferERC20.selector,
            address(token),
            recipient,
            amount
        );

        _fullProposal(address(treasury), data, "Transfer 10k GOV to recipient");

        assertEq(token.balanceOf(recipient), balanceBefore + amount);
        assertEq(treasury.tokenBalance(address(token)), 40_000 * 1e18);
    }

    // ─── TEST 7: Governance changes fee percentage ────────────────────────────
    function test_E2E_ChangeFeePercentage() public {
        assertEq(treasury.feePercentage(), 100); // 1%

        bytes memory data = abi.encodeWithSelector(
            Treasury.setFeePercentage.selector,
            uint256(200) // 2%
        );

        _fullProposal(address(treasury), data, "Change fee to 2%");

        assertEq(treasury.feePercentage(), 200);
    }

    // ─── TEST 8: Cannot set fee above 10% ─────────────────────────────────────
    function test_FeeCannotExceed10Percent() public {
        // Direct call from timelock (simulate)
        vm.prank(address(timelock));
        vm.expectRevert("Fee too high");
        treasury.setFeePercentage(1001);
    }

    // ─── TEST 9: Box retrieve returns 0 initially ─────────────────────────────
    function test_BoxInitialValue() public view {
        assertEq(box.retrieve(), 0);
    }

    // ─── TEST 10: Two sequential governance proposals ─────────────────────────
    function test_TwoSequentialProposals() public {
        // First: store 42
        _fullProposal(
            address(box),
            abi.encodeWithSelector(Box.store.selector, 42),
            "First: store 42"
        );
        assertEq(box.retrieve(), 42);

        // Second: store 100
        _fullProposal(
            address(box),
            abi.encodeWithSelector(Box.store.selector, 100),
            "Second: store 100"
        );
        assertEq(box.retrieve(), 100);
    }

    // ─── TEST 11: Treasury ETH balance updates after transfer ─────────────────
    function test_TreasuryBalanceUpdatesAfterTransfer() public {
        uint256 before = treasury.ethBalance();

        _fullProposal(
            address(treasury),
            abi.encodeWithSelector(Treasury.transferETH.selector, payable(recipient), 2 ether),
            "Transfer 2 ETH"
        );

        assertEq(treasury.ethBalance(), before - 2 ether);
    }

    // ─── TEST 12: Cannot transfer more ETH than treasury holds ────────────────
    function test_CannotTransferMoreThanBalance() public {
        // Simulate timelock calling treasury with too much ETH
        vm.prank(address(timelock));
        vm.expectRevert("Insufficient ETH");
        treasury.transferETH(payable(recipient), 100 ether);
    }
}
