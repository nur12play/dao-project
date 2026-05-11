// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/GovernanceToken.sol";
import "../src/TokenVesting.sol";

contract GovernanceTokenTest is Test {
    GovernanceToken public token;
    TokenVesting    public vesting;

    address public treasury  = makeAddr("treasury");
    address public airdrop   = makeAddr("airdrop");
    address public liquidity = makeAddr("liquidity");
    address public alice     = makeAddr("alice");
    address public bob       = makeAddr("bob");
    address public delegatee = makeAddr("delegatee");

    uint256 internal signerKey = 0xA11CE;
    address internal signer    = vm.addr(signerKey);

    function setUp() public {
        vesting = new TokenVesting(address(0));

        token = new GovernanceToken(
            address(vesting),
            treasury,
            airdrop,
            liquidity
        );

        vesting.setToken(address(token));
    }

    function test_InitialDistribution() public view {
        assertEq(token.totalSupply(), 1_000_000 * 1e18);
        assertEq(token.balanceOf(address(vesting)), token.TEAM_AMOUNT());
        assertEq(token.balanceOf(treasury),         token.TREASURY_AMOUNT());
        assertEq(token.balanceOf(airdrop),          token.AIRDROP_AMOUNT());
        assertEq(token.balanceOf(liquidity),        token.LIQUIDITY_AMOUNT());
    }

    function test_DistributionPercentages() public view {
        uint256 total = token.TOTAL_SUPPLY();
        assertEq(token.TEAM_AMOUNT(),      (total * 40) / 100);
        assertEq(token.TREASURY_AMOUNT(),  (total * 30) / 100);
        assertEq(token.AIRDROP_AMOUNT(),   (total * 20) / 100);
        assertEq(token.LIQUIDITY_AMOUNT(), (total * 10) / 100);
    }

    function test_SelfDelegation() public {
        assertEq(token.getVotes(airdrop), 0);
        vm.prank(airdrop);
        token.delegate(airdrop);
        assertEq(token.getVotes(airdrop), token.AIRDROP_AMOUNT());
    }

    function test_DelegateToOther() public {
        vm.prank(airdrop);
        token.delegate(delegatee);
        assertEq(token.getVotes(delegatee), token.AIRDROP_AMOUNT());
        assertEq(token.getVotes(airdrop),   0);
        assertEq(token.delegates(airdrop),  delegatee);
    }

    function test_VotingPowerSnapshot() public {
        vm.prank(airdrop);
        token.delegate(airdrop);

        uint256 blockBefore = block.number;
        vm.roll(block.number + 1);

        assertEq(token.getPastVotes(airdrop, blockBefore), token.AIRDROP_AMOUNT());

        uint256 airdropAmount = token.AIRDROP_AMOUNT(); // кэшируем до prank

        vm.prank(airdrop);
        token.transfer(alice, airdropAmount); // prank сгорает здесь

        vm.roll(block.number + 1);
        assertEq(token.getPastVotes(airdrop, blockBefore), airdropAmount); // snapshot не изменился
        assertEq(token.getVotes(airdrop), 0); // текущий баланс = 0
    }

    function test_Permit() public {
        vm.prank(airdrop);
        token.transfer(signer, 1000 * 1e18);

        uint256 amount   = 500 * 1e18;
        uint256 deadline = block.timestamp + 1 hours;
        uint256 nonce    = token.nonces(signer);

        bytes32 DOMAIN_SEPARATOR = token.DOMAIN_SEPARATOR();
        bytes32 PERMIT_TYPEHASH  = keccak256(
            "Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"
        );
        bytes32 structHash = keccak256(
            abi.encode(PERMIT_TYPEHASH, signer, alice, amount, nonce, deadline)
        );
        bytes32 digest = keccak256(
            abi.encodePacked("\x19\x01", DOMAIN_SEPARATOR, structHash)
        );

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerKey, digest);
        token.permit(signer, alice, amount, deadline, v, r, s);

        assertEq(token.allowance(signer, alice), amount);
        assertEq(token.nonces(signer), nonce + 1);
    }

    function test_VestingLinearRelease() public {
        uint256 vestAmount = 100_000 * 1e18;
        vesting.createSchedule(alice, vestAmount, block.timestamp);

        assertEq(vesting.releasable(alice), 0);

        vm.warp(block.timestamp + 182 days);
        uint256 releasable6m = vesting.releasable(alice);
        assertApproxEqRel(releasable6m, vestAmount / 2, 0.01e18);

        vm.prank(alice);
        vesting.release();
        assertEq(token.balanceOf(alice), releasable6m);
    }

    function test_VestingFullyVestedAfterDuration() public {
        uint256 vestAmount = 50_000 * 1e18;
        vesting.createSchedule(bob, vestAmount, block.timestamp);

        vm.warp(block.timestamp + 365 days + 1);
        assertEq(vesting.releasable(bob), vestAmount);

        vm.prank(bob);
        vesting.release();
        assertEq(token.balanceOf(bob), vestAmount);
        assertEq(vesting.releasable(bob), 0);
    }

    function test_VestingRevoke() public {
        uint256 vestAmount = 80_000 * 1e18;
        vesting.createSchedule(alice, vestAmount, block.timestamp);

        vm.warp(block.timestamp + 182 days);

        uint256 vestedSoFar = vesting.vested(alice);
        uint256 unvested    = vestAmount - vestedSoFar;
        uint256 ownerBefore = token.balanceOf(address(this));

        vesting.revoke(alice);

        assertEq(token.balanceOf(address(this)), ownerBefore + unvested);

        vm.prank(alice);
        vm.expectRevert("Schedule revoked");
        vesting.release();
    }

    function test_CannotReleaseWithoutSchedule() public {
        vm.prank(alice);
        vm.expectRevert("No schedule");
        vesting.release();
    }

    function test_CannotCreateDuplicateSchedule() public {
        vesting.createSchedule(alice, 1000 * 1e18, block.timestamp);
        vm.expectRevert("Schedule exists");
        vesting.createSchedule(alice, 1000 * 1e18, block.timestamp);
    }

    function test_VotingPowerFollowsTokens() public {
        vm.prank(airdrop);
        token.delegate(airdrop);

        vm.prank(airdrop);
        token.transfer(alice, 10_000 * 1e18);

        vm.prank(alice);
        token.delegate(alice);

        assertEq(token.getVotes(alice),   10_000 * 1e18);
        assertEq(token.getVotes(airdrop), token.AIRDROP_AMOUNT() - 10_000 * 1e18);
    }
}