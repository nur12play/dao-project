// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/ERC20Votes.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

contract GovernanceToken is ERC20, ERC20Permit, ERC20Votes, Ownable {
    uint256 public constant TOTAL_SUPPLY     = 1_000_000 * 1e18;
    uint256 public constant TEAM_AMOUNT      = (TOTAL_SUPPLY * 40) / 100;
    uint256 public constant TREASURY_AMOUNT  = (TOTAL_SUPPLY * 30) / 100;
    uint256 public constant AIRDROP_AMOUNT   = (TOTAL_SUPPLY * 20) / 100;
    uint256 public constant LIQUIDITY_AMOUNT = (TOTAL_SUPPLY * 10) / 100;

    address public immutable vestingContract;
    address public immutable treasury;
    address public immutable airdrop;
    address public immutable liquidity;

    event TokensDistributed(
        address indexed vesting,
        address indexed treasury,
        address indexed airdrop,
        address liquidity,
        uint256 totalSupply
    );

    constructor(
        address _vesting,
        address _treasury,
        address _airdrop,
        address _liquidity
    )
        ERC20("GovernanceToken", "GOV")
        ERC20Permit("GovernanceToken")
        Ownable(msg.sender)
    {
        require(_vesting   != address(0), "Zero vesting");
        require(_treasury  != address(0), "Zero treasury");
        require(_airdrop   != address(0), "Zero airdrop");
        require(_liquidity != address(0), "Zero liquidity");

        vestingContract = _vesting;
        treasury        = _treasury;
        airdrop         = _airdrop;
        liquidity       = _liquidity;

        _mint(_vesting,   TEAM_AMOUNT);
        _mint(_treasury,  TREASURY_AMOUNT);
        _mint(_airdrop,   AIRDROP_AMOUNT);
        _mint(_liquidity, LIQUIDITY_AMOUNT);

        emit TokensDistributed(_vesting, _treasury, _airdrop, _liquidity, TOTAL_SUPPLY);
    }

    function _update(address from, address to, uint256 value)
        internal
        override(ERC20, ERC20Votes)
    {
        super._update(from, to, value);
    }

    function nonces(address owner)
        public
        view
        override(ERC20Permit, Nonces)
        returns (uint256)
    {
        return super.nonces(owner);
    }
}