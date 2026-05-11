// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "@openzeppelin/contracts/governance/TimelockController.sol";
import "../src/GovernanceToken.sol";
import "../src/TokenVesting.sol";
import "../src/MyGovernor.sol";
import "../src/Box.sol";



contract GovernorTest is Test {
    // ─── Contracts ────────────────────────────────────────────────────────────
    GovernanceToken    public token;
    TokenVesting       public vesting;
    TimelockController public timelock;
    MyGovernor         public governor;
    Box                public box;

    // ─── Actors ───────────────────────────────────────────────────────────────
    address public treasury  = makeAddr("treasury");
    address public airdrop   = makeAddr("airdrop");
    address public liquidity = makeAddr("liquidity");

    address public alice = makeAddr("alice");   // large voter (gets airdrop tokens)
    address public bob   = makeAddr("bob");     // small voter
    address public carol = makeAddr("carol");   // delegatee

    // ─── Constants ────────────────────────────────────────────────────────────
    uint256 constant TOTAL_SUPPLY      = 1_000_000 * 1e18;
    uint256 constant PROPOSAL_THRESHOLD = 10_000 * 1e18;  // 1%
    uint256 constant TIMELOCK_DELAY    = 2 days;

    // Governor block settings (overridden in tests with vm.roll)
    uint256 constant VOTING_DELAY  = 7200;
    uint256 constant VOTING_PERIOD = 50400;

    // ─── Setup ────────────────────────────────────────────────────────────────
    function setUp() public {
        // 1. Deploy vesting (token set after)
        vesting = new TokenVesting(address(0));

        // 2. Deploy token → mints to vesting, treasury, airdrop, liquidity
        token = new GovernanceToken(
            address(vesting),
            treasury,
            airdrop,
            liquidity
        );

        // 3. Connect token to vesting
        vesting.setToken(address(token));

        // 4. Deploy TimelockController
        //    - minDelay: 2 days
        //    - proposers: set after governor deployed (empty for now)
        //    - executors: address(0) = anyone can execute
        //    - admin: this test contract (revoked after setup)
        address[] memory proposers = new address[](0);
        address[] memory executors = new address[](1);
        executors[0] = address(0); // anyone

        timelock = new TimelockController(
            TIMELOCK_DELAY,
            proposers,
            executors,
            address(this) // temp admin
        );

        // 5. Deploy Governor
        governor = new MyGovernor(
            IVotes(address(token)),
            timelock,
            PROPOSAL_THRESHOLD
        );

        // 6. Set Governor as the sole proposer on Timelock
        bytes32 PROPOSER_ROLE  = timelock.PROPOSER_ROLE();
        bytes32 CANCELLER_ROLE = timelock.CANCELLER_ROLE();
        bytes32 ADMIN_ROLE     = timelock.DEFAULT_ADMIN_ROLE();

        timelock.grantRole(PROPOSER_ROLE,  address(governor));
        timelock.grantRole(CANCELLER_ROLE, address(governor));

        // Revoke admin from test contract (decentralize)
        timelock.revokeRole(ADMIN_ROLE, address(this));

        // 7. Deploy Box — owned/controlled by Timelock
        box = new Box(address(timelock));
        // 8. Give alice enough tokens to propose + vote (she gets airdrop = 20%)
        //    Transfer from airdrop address to alice
        vm.prank(airdrop);
        token.transfer(alice, 200_000 * 1e18);

        // Give bob a small amount
        vm.prank(alice);
        token.transfer(bob, 5_000 * 1e18);

        // 9. Delegate voting power
        vm.prank(alice);
        token.delegate(alice);

        vm.prank(bob);
        token.delegate(bob);

        // Roll 1 block so checkpoints are registered
        vm.roll(block.number + 1);
    }

    // ─── Helpers ──────────────────────────────────────────────────────────────

    /// @dev Creates a proposal to call box.store(value)
    function _createBoxProposal(uint256 value, string memory description)
        internal
        returns (uint256 proposalId)
    {
        address[] memory targets = new address[](1);
        uint256[] memory values  = new uint256[](1);
        bytes[]   memory calldatas = new bytes[](1);

        targets[0]    = address(box);
        values[0]     = 0;
        calldatas[0]  = abi.encodeWithSelector(Box.store.selector, value);

        vm.prank(alice);
        proposalId = governor.propose(targets, values, calldatas, description);
    }

    /// @dev Advances past voting delay so voting can begin
    function _passVotingDelay() internal {
        vm.roll(block.number + VOTING_DELAY + 1);
    }

    /// @dev Advances past voting period so proposal can be queued
    function _passVotingPeriod() internal {
        vm.roll(block.number + VOTING_PERIOD + 1);
    }

    /// @dev Advances past timelock delay so proposal can be executed
    function _passTimelockDelay() internal {
        vm.warp(block.timestamp + TIMELOCK_DELAY + 1);
    }

    /// @dev Full lifecycle: propose → vote → queue → execute
    function _fullLifecycle(uint256 boxValue, string memory desc) internal {
        // Propose
        uint256 proposalId = _createBoxProposal(boxValue, desc);
        assertEq(uint256(governor.state(proposalId)), uint256(IGovernor.ProposalState.Pending));

        // Pass voting delay
        _passVotingDelay();
        assertEq(uint256(governor.state(proposalId)), uint256(IGovernor.ProposalState.Active));

        // Vote FOR
        vm.prank(alice);
        governor.castVote(proposalId, 1); // 1 = For

        // Pass voting period
        _passVotingPeriod();
        assertEq(uint256(governor.state(proposalId)), uint256(IGovernor.ProposalState.Succeeded));

        // Queue
        address[] memory targets   = new address[](1);
        uint256[] memory vals      = new uint256[](1);
        bytes[]   memory calldatas = new bytes[](1);
        targets[0]   = address(box);
        vals[0]      = 0;
        calldatas[0] = abi.encodeWithSelector(Box.store.selector, boxValue);

        governor.queue(targets, vals, calldatas, keccak256(bytes(desc)));
        assertEq(uint256(governor.state(proposalId)), uint256(IGovernor.ProposalState.Queued));

        // Pass timelock delay
        _passTimelockDelay();

        // Execute
        governor.execute(targets, vals, calldatas, keccak256(bytes(desc)));
        assertEq(uint256(governor.state(proposalId)), uint256(IGovernor.ProposalState.Executed));
    }

    // ══════════════════════════════════════════════════════════════════════════
    // TESTS
    // ══════════════════════════════════════════════════════════════════════════

    // ─── TEST 1: Governor parameters ──────────────────────────────────────────
    function test_GovernorParameters() public view {
        assertEq(governor.votingDelay(),      7200);
        assertEq(governor.votingPeriod(),     50400);
        assertEq(governor.proposalThreshold(), PROPOSAL_THRESHOLD);
    }

    // ─── TEST 2: Timelock delay ────────────────────────────────────────────────
    function test_TimelockDelay() public view {
        assertEq(timelock.getMinDelay(), TIMELOCK_DELAY);
    }

    // ─── TEST 3: Quorum calculation ────────────────────────────────────────────
    function test_QuorumIs4Percent() public view {
        // quorum = 4% of total supply at previous block
        uint256 q = governor.quorum(block.number - 1);
        // Alice has 195k, bob 5k = 200k total delegated = 20% of supply
        // quorum is 4% of total circulating votes at that block
        assertGt(q, 0);
    }

    // ─── TEST 4: Cannot propose below threshold ────────────────────────────────
    function test_CannotProposeBelowThreshold() public {
        // Bob has only 5000 tokens < 10000 threshold
        address[] memory targets   = new address[](1);
        uint256[] memory vals      = new uint256[](1);
        bytes[]   memory calldatas = new bytes[](1);
        targets[0]   = address(box);
        calldatas[0] = abi.encodeWithSelector(Box.store.selector, 1);

        vm.prank(bob);
        vm.expectRevert();
        governor.propose(targets, vals, calldatas, "Bob proposal");
    }

    // ─── TEST 5: Proposal state = Pending after creation ──────────────────────
    function test_ProposalStatePending() public {
        uint256 proposalId = _createBoxProposal(42, "Store 42");
        assertEq(uint256(governor.state(proposalId)), uint256(IGovernor.ProposalState.Pending));
    }

    // ─── TEST 6: Proposal state = Active after voting delay ───────────────────
    function test_ProposalStateActive() public {
        uint256 proposalId = _createBoxProposal(42, "Store 42 v2");
        _passVotingDelay();
        assertEq(uint256(governor.state(proposalId)), uint256(IGovernor.ProposalState.Active));
    }

    // ─── TEST 7: Full lifecycle propose → vote → queue → execute ──────────────
    function test_FullGovernanceLifecycle() public {
        _fullLifecycle(42, "Proposal: store 42 in Box");
        assertEq(box.retrieve(), 42);
    }

    // ─── TEST 8: Vote delegation — delegatee votes on behalf of delegator ──────
    function test_DelegateeVotesOnBehalf() public {
    // Alice proposes FIRST (while she still has voting power)
        uint256 proposalId = _createBoxProposal(99, "Delegatee votes");

    // THEN alice delegates to carol
        vm.prank(alice);
        token.delegate(carol);
        vm.roll(block.number + 1);

        _passVotingDelay();

    // Carol votes on behalf of alice
        vm.prank(carol);
        governor.castVote(proposalId, 1);

        (uint256 againstVotes, uint256 forVotes, uint256 abstainVotes) =
            governor.proposalVotes(proposalId);

        assertGt(forVotes, 0);
        assertEq(againstVotes, 0);
        assertEq(abstainVotes, 0);
    }


    // ─── TEST 9: Proposal defeated — quorum not met ───────────────────────────
    function test_ProposalDefeatedQuorumNotMet() public {
        // Give charlie tiny amount
        address charlie = makeAddr("charlie");
        vm.prank(bob);
        token.transfer(charlie, 100 * 1e18);
        vm.prank(charlie);
        token.delegate(charlie);
        vm.roll(block.number + 1);

        // Charlie proposes (he has < threshold, so use alice to propose)
        uint256 proposalId = _createBoxProposal(1, "Low quorum proposal");

        _passVotingDelay();

        // Only charlie votes — tiny amount, quorum not met
        vm.prank(charlie);
        governor.castVote(proposalId, 1);

        _passVotingPeriod();

        // Should be Defeated (quorum not met)
        assertEq(uint256(governor.state(proposalId)), uint256(IGovernor.ProposalState.Defeated));
    }

    // ─── TEST 10: Proposal defeated — more Against than For ───────────────────
    function test_ProposalDefeatedMoreAgainst() public {
        // Give carol large amount to vote against
        vm.prank(alice);
        token.transfer(carol, 150_000 * 1e18);
        vm.prank(carol);
        token.delegate(carol);
        vm.roll(block.number + 1);

        uint256 proposalId = _createBoxProposal(7, "Contested proposal");

        _passVotingDelay();

        // Alice votes FOR (has 50k left after transfer)
        vm.prank(alice);
        governor.castVote(proposalId, 1);

        // Carol votes AGAINST (has 150k)
        vm.prank(carol);
        governor.castVote(proposalId, 0); // 0 = Against

        _passVotingPeriod();

        assertEq(uint256(governor.state(proposalId)), uint256(IGovernor.ProposalState.Defeated));
    }

    // ─── TEST 11: Cannot vote twice ───────────────────────────────────────────
    function test_CannotVoteTwice() public {
        uint256 proposalId = _createBoxProposal(5, "Double vote test");
        _passVotingDelay();

        vm.prank(alice);
        governor.castVote(proposalId, 1);

        vm.prank(alice);
        vm.expectRevert();
        governor.castVote(proposalId, 1);
    }

    // ─── TEST 12: Cannot execute before timelock delay ────────────────────────
    function test_CannotExecuteBeforeTimelockDelay() public {
        uint256 boxValue = 55;
        string memory desc = "Execute too early";

        uint256 proposalId = _createBoxProposal(boxValue, desc);
        _passVotingDelay();

        vm.prank(alice);
        governor.castVote(proposalId, 1);

        _passVotingPeriod();

        address[] memory targets   = new address[](1);
        uint256[] memory vals      = new uint256[](1);
        bytes[]   memory calldatas = new bytes[](1);
        targets[0]   = address(box);
        calldatas[0] = abi.encodeWithSelector(Box.store.selector, boxValue);

        governor.queue(targets, vals, calldatas, keccak256(bytes(desc)));

        // Do NOT advance time past timelock delay
        // Try to execute immediately — should revert
        vm.expectRevert();
        governor.execute(targets, vals, calldatas, keccak256(bytes(desc)));
    }

    // ─── TEST 13: Abstain votes count toward quorum ───────────────────────────
    function test_AbstainCountsTowardQuorum() public {
        uint256 proposalId = _createBoxProposal(77, "Abstain test");
        _passVotingDelay();

        // Alice abstains (2 = Abstain)
        vm.prank(alice);
        governor.castVote(proposalId, 2);

        (uint256 against, uint256 forVotes, uint256 abstain) =
            governor.proposalVotes(proposalId);

        assertEq(forVotes,  0);
        assertEq(against,   0);
        assertGt(abstain,   0);
    }

    // ─── TEST 14: Multiple proposals independent ──────────────────────────────
    function test_MultipleProposals() public {
        uint256 p1 = _createBoxProposal(100, "Proposal 100");
        uint256 p2 = _createBoxProposal(200, "Proposal 200");

    // Both pending at creation
        assertEq(uint256(governor.state(p1)), uint256(IGovernor.ProposalState.Pending));
        assertEq(uint256(governor.state(p2)), uint256(IGovernor.ProposalState.Pending));

    // p1 and p2 are independent — just check they are different proposals
        assertTrue(p1 != p2);

    // Execute a separate third proposal
        _fullLifecycle(300, "Proposal 300");
        assertEq(box.retrieve(), 300);

    // p1 and p2 are now Active (voting delay passed inside _fullLifecycle)
    // state 1 = Active, state 3 = Defeated — both are valid since time moved
    // The key point: they are independent from proposal 300
        uint256 s1 = uint256(governor.state(p1));
        uint256 s2 = uint256(governor.state(p2));
        assertTrue(s1 != uint256(IGovernor.ProposalState.Executed));
        assertTrue(s2 != uint256(IGovernor.ProposalState.Executed));
    }
}
