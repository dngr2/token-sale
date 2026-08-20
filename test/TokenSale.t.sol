// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {TokenSale} from "../src/TokenSale.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {FeeOnTransferERC20} from "./mocks/FeeOnTransferERC20.sol";
import {MerkleLib} from "./utils/MerkleLib.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract TokenSaleTest is Test {
    // Absolute base timestamp; all warps are vm.warp(T0 + n).
    uint256 internal constant T0 = 1_000_000;

    MockERC20 internal saleToken;
    MockERC20 internal payToken;

    address internal seller = makeAddr("seller");
    address internal feeRecipient = makeAddr("feeRecipient");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");

    uint256 internal constant PRICE = 0.5e18; // 0.5 payment per sale token => 2 sale tokens per payment
    uint256 internal constant SOFT_CAP = 100e18;
    uint256 internal constant HARD_CAP = 1000e18;
    uint256 internal constant MIN_WALLET = 1e18;
    uint256 internal constant MAX_WALLET = 500e18;
    uint16 internal constant FEE_BPS = 300; // 3%

    uint64 internal startTime;
    uint64 internal endTime;

    function setUp() public {
        vm.warp(T0);
        saleToken = new MockERC20("Sale", "SALE", 18);
        payToken = new MockERC20("Pay", "PAY", 18);
        startTime = uint64(T0 + 100);
        endTime = uint64(T0 + 100 + 1 days);
    }

    // ----------------------------------------------------------------------------------------
    // Helpers
    // ----------------------------------------------------------------------------------------

    function _config(bytes32 root, uint64 vestCliff, uint64 vestDuration)
        internal
        view
        returns (TokenSale.SaleConfig memory)
    {
        return TokenSale.SaleConfig({
            saleToken: address(saleToken),
            paymentToken: address(payToken),
            price: PRICE,
            softCap: SOFT_CAP,
            hardCap: HARD_CAP,
            minPerWallet: MIN_WALLET,
            maxPerWallet: MAX_WALLET,
            startTime: startTime,
            endTime: endTime,
            vestCliff: vestCliff,
            vestDuration: vestDuration,
            allowlistRoot: root
        });
    }

    function _deploy(bytes32 root, uint64 vestCliff, uint64 vestDuration) internal returns (TokenSale) {
        TokenSale sale = new TokenSale(_config(root, vestCliff, vestDuration), seller, FEE_BPS, feeRecipient);
        // seller funds enough sale tokens to cover the hard cap
        uint256 needed = sale.saleTokensForHardCap();
        saleToken.mint(address(sale), needed);
        return sale;
    }

    address internal _lastSale;

    function _deployPublic() internal returns (TokenSale sale) {
        sale = _deploy(bytes32(0), 0, 0);
        _lastSale = address(sale);
    }

    function _buy(TokenSale sale, address who, uint256 amount) internal {
        payToken.mint(who, amount);
        vm.startPrank(who);
        payToken.approve(address(sale), amount);
        bytes32[] memory empty;
        sale.buy(amount, empty);
        vm.stopPrank();
    }

    // ----------------------------------------------------------------------------------------
    // Window & validation
    // ----------------------------------------------------------------------------------------

    function test_buy_withinWindow() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 50e18);
        assertEq(sale.raised(), 50e18);
        assertEq(sale.purchased(alice), 100e18); // 50 * 2
        assertEq(sale.contributed(alice), 50e18);
    }

    function test_buy_beforeStart_reverts() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 50); // before start
        payToken.mint(alice, 50e18);
        vm.startPrank(alice);
        payToken.approve(address(sale), 50e18);
        bytes32[] memory empty;
        vm.expectRevert(TokenSale.NotStarted.selector);
        sale.buy(50e18, empty);
        vm.stopPrank();
    }

    function test_buy_afterEnd_reverts() public {
        TokenSale sale = _deployPublic();
        vm.warp(uint256(endTime) + 1);
        payToken.mint(alice, 50e18);
        vm.startPrank(alice);
        payToken.approve(address(sale), 50e18);
        bytes32[] memory empty;
        vm.expectRevert(TokenSale.Ended.selector);
        sale.buy(50e18, empty);
        vm.stopPrank();
    }

    function test_buy_belowMin_reverts() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        payToken.mint(alice, 1e18);
        vm.startPrank(alice);
        payToken.approve(address(sale), 1e18);
        bytes32[] memory empty;
        vm.expectRevert(TokenSale.BelowMinPerWallet.selector);
        sale.buy(MIN_WALLET - 1, empty);
        vm.stopPrank();
    }

    function test_buy_aboveMax_reverts() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        payToken.mint(alice, 1000e18);
        vm.startPrank(alice);
        payToken.approve(address(sale), 1000e18);
        bytes32[] memory empty;
        vm.expectRevert(TokenSale.AboveMaxPerWallet.selector);
        sale.buy(MAX_WALLET + 1, empty);
        vm.stopPrank();
    }

    function test_buy_cumulativeMaxEnforced() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 400e18);
        // second buy pushes over max (400 + 200 > 500)
        payToken.mint(alice, 200e18);
        vm.startPrank(alice);
        payToken.approve(address(sale), 200e18);
        bytes32[] memory empty;
        vm.expectRevert(TokenSale.AboveMaxPerWallet.selector);
        sale.buy(200e18, empty);
        vm.stopPrank();
    }

    function test_buy_hardCapCrossing_reverts() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        // fill to just under hard cap with several wallets (max 500 each)
        _buy(sale, alice, 500e18);
        _buy(sale, bob, 490e18);
        assertEq(sale.raised(), 990e18);
        // carol tries to buy 20 -> crosses 1000 hard cap -> revert (not partial fill)
        payToken.mint(carol, 20e18);
        vm.startPrank(carol);
        payToken.approve(address(sale), 20e18);
        bytes32[] memory empty;
        vm.expectRevert(TokenSale.HardCapExceeded.selector);
        sale.buy(20e18, empty);
        vm.stopPrank();
        // exact fill to hard cap is allowed
        _buy(sale, carol, 10e18);
        assertEq(sale.raised(), HARD_CAP);
    }

    function test_buy_underfunded_reverts() public {
        // deploy but do NOT fund enough sale tokens
        TokenSale sale = new TokenSale(_config(bytes32(0), 0, 0), seller, FEE_BPS, feeRecipient);
        saleToken.mint(address(sale), 10e18); // far too little
        vm.warp(T0 + 200);
        payToken.mint(alice, 50e18);
        vm.startPrank(alice);
        payToken.approve(address(sale), 50e18);
        bytes32[] memory empty;
        vm.expectRevert(TokenSale.Underfunded.selector);
        sale.buy(50e18, empty); // needs 100 sale tokens, only 10 funded
        vm.stopPrank();
    }

    // ----------------------------------------------------------------------------------------
    // Allowlist
    // ----------------------------------------------------------------------------------------

    function _allowlist() internal view returns (bytes32 root, bytes32[] memory leaves) {
        leaves = new bytes32[](3);
        leaves[0] = keccak256(abi.encodePacked(alice));
        leaves[1] = keccak256(abi.encodePacked(bob));
        leaves[2] = keccak256(abi.encodePacked(carol));
        root = MerkleLib.getRoot(leaves);
    }

    function test_allowlist_validProof_succeeds() public {
        (bytes32 root, bytes32[] memory leaves) = _allowlist();
        TokenSale sale = _deploy(root, 0, 0);
        vm.warp(T0 + 200);
        bytes32[] memory proof = MerkleLib.getProof(leaves, 0); // alice
        payToken.mint(alice, 50e18);
        vm.startPrank(alice);
        payToken.approve(address(sale), 50e18);
        sale.buy(50e18, proof);
        vm.stopPrank();
        assertEq(sale.purchased(alice), 100e18);
    }

    function test_allowlist_noProof_reverts() public {
        (bytes32 root,) = _allowlist();
        TokenSale sale = _deploy(root, 0, 0);
        vm.warp(T0 + 200);
        payToken.mint(alice, 50e18);
        vm.startPrank(alice);
        payToken.approve(address(sale), 50e18);
        bytes32[] memory empty;
        vm.expectRevert(TokenSale.NotAllowlisted.selector);
        sale.buy(50e18, empty);
        vm.stopPrank();
    }

    function test_allowlist_nonMember_reverts() public {
        (bytes32 root, bytes32[] memory leaves) = _allowlist();
        TokenSale sale = _deploy(root, 0, 0);
        vm.warp(T0 + 200);
        address dave = makeAddr("dave");
        bytes32[] memory proof = MerkleLib.getProof(leaves, 0); // alice's proof, not dave's
        payToken.mint(dave, 50e18);
        vm.startPrank(dave);
        payToken.approve(address(sale), 50e18);
        vm.expectRevert(TokenSale.NotAllowlisted.selector);
        sale.buy(50e18, proof);
        vm.stopPrank();
    }

    // ----------------------------------------------------------------------------------------
    // Success path (no vesting)
    // ----------------------------------------------------------------------------------------

    function test_success_claimInstant() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 100e18); // raised == softcap
        _buy(sale, bob, 50e18);
        vm.warp(uint256(endTime) + 1);
        assertTrue(sale.succeeded());

        vm.prank(alice);
        sale.claim();
        assertEq(saleToken.balanceOf(alice), 200e18);

        vm.prank(bob);
        sale.claim();
        assertEq(saleToken.balanceOf(bob), 100e18);
    }

    function test_success_doubleClaim_reverts() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 100e18);
        vm.warp(uint256(endTime) + 1);
        vm.prank(alice);
        sale.claim();
        vm.prank(alice);
        vm.expectRevert(TokenSale.NothingToClaim.selector);
        sale.claim();
    }

    function test_success_withdrawProceeds_feeExact() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 200e18);
        _buy(sale, bob, 100e18);
        uint256 raised = sale.raised();
        assertEq(raised, 300e18);
        vm.warp(uint256(endTime) + 1);

        uint256 expectedFee = (raised * FEE_BPS) / 10_000;
        uint256 expectedProceeds = raised - expectedFee;

        vm.prank(seller);
        sale.withdrawProceeds();

        assertEq(payToken.balanceOf(feeRecipient), expectedFee);
        assertEq(payToken.balanceOf(seller), expectedProceeds);
        assertEq(expectedFee + expectedProceeds, raised);
    }

    function test_success_withdrawProceeds_twice_reverts() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 200e18);
        vm.warp(uint256(endTime) + 1);
        vm.prank(seller);
        sale.withdrawProceeds();
        vm.prank(seller);
        vm.expectRevert(TokenSale.AlreadyWithdrawn.selector);
        sale.withdrawProceeds();
    }

    function test_success_withdrawUnsold_returnsRemainder() public {
        TokenSale sale = _deployPublic();
        uint256 funded = sale.saleTokensForHardCap(); // 2000e18
        vm.warp(T0 + 200);
        _buy(sale, alice, 200e18); // sells 400 sale tokens
        vm.warp(uint256(endTime) + 1);

        uint256 sold = sale.soldTokens();
        assertEq(sold, 400e18);

        vm.prank(seller);
        sale.withdrawSaleTokens();
        assertEq(saleToken.balanceOf(seller), funded - sold);

        // buyer can still claim their sold tokens afterwards
        vm.prank(alice);
        sale.claim();
        assertEq(saleToken.balanceOf(alice), 400e18);
    }

    function test_success_claimBeforeEnd_reverts() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 100e18);
        vm.prank(alice);
        vm.expectRevert(TokenSale.NotEnded.selector);
        sale.claim();
    }

    // ----------------------------------------------------------------------------------------
    // Success path (vesting)
    // ----------------------------------------------------------------------------------------

    function test_vesting_linear() public {
        uint64 cliff = 10 days;
        uint64 duration = 100 days;
        TokenSale sale = _deploy(bytes32(0), cliff, duration);
        _lastSale = address(sale);
        vm.warp(T0 + 200);
        _buy(sale, alice, 100e18); // 200 sale tokens purchased
        uint256 total = sale.purchased(alice);
        assertEq(total, 200e18);
        vm.warp(uint256(endTime) + 1);
        assertTrue(sale.succeeded());

        // before cliff: nothing
        assertEq(sale.claimable(alice), 0);
        vm.prank(alice);
        vm.expectRevert(TokenSale.NothingToClaim.selector);
        sale.claim();

        // just after cliff: linear fraction (cliff/duration of total)
        vm.warp(uint256(endTime) + cliff);
        assertEq(sale.claimable(alice), (total * cliff) / duration);

        // halfway
        vm.warp(uint256(endTime) + duration / 2);
        assertEq(sale.claimable(alice), total / 2);

        // claim halfway, then continue vesting
        vm.prank(alice);
        sale.claim();
        assertEq(saleToken.balanceOf(alice), total / 2);

        // after full duration: remainder claimable
        vm.warp(uint256(endTime) + duration + 1);
        assertEq(sale.claimable(alice), total - total / 2);
        vm.prank(alice);
        sale.claim();
        assertEq(saleToken.balanceOf(alice), total);

        // fully claimed -> further claim reverts
        vm.prank(alice);
        vm.expectRevert(TokenSale.NothingToClaim.selector);
        sale.claim();
    }

    // ----------------------------------------------------------------------------------------
    // Failure path
    // ----------------------------------------------------------------------------------------

    function test_failure_refundExact() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 50e18); // below soft cap (100)
        _buy(sale, bob, 30e18);
        vm.warp(uint256(endTime) + 1);
        assertTrue(sale.failed());

        vm.prank(alice);
        sale.refund();
        assertEq(payToken.balanceOf(alice), 50e18);

        vm.prank(bob);
        sale.refund();
        assertEq(payToken.balanceOf(bob), 30e18);
    }

    function test_failure_doubleRefund_reverts() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 50e18);
        vm.warp(uint256(endTime) + 1);
        vm.prank(alice);
        sale.refund();
        vm.prank(alice);
        vm.expectRevert(TokenSale.AlreadyRefunded.selector);
        sale.refund();
    }

    function test_failure_claimReverts() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 50e18);
        vm.warp(uint256(endTime) + 1);
        vm.prank(alice);
        vm.expectRevert(TokenSale.SaleFailed.selector);
        sale.claim();
    }

    function test_failure_noFeeTaken_sellerRecoversAll() public {
        TokenSale sale = _deployPublic();
        uint256 funded = sale.saleTokensForHardCap();
        vm.warp(T0 + 200);
        _buy(sale, alice, 50e18);
        vm.warp(uint256(endTime) + 1);

        // seller cannot withdraw proceeds on failure
        vm.prank(seller);
        vm.expectRevert(TokenSale.SaleFailed.selector);
        sale.withdrawProceeds();

        // seller recovers ALL sale tokens
        vm.prank(seller);
        sale.withdrawSaleTokens();
        assertEq(saleToken.balanceOf(seller), funded);

        // no fee anywhere
        assertEq(payToken.balanceOf(feeRecipient), 0);
        assertEq(payToken.balanceOf(seller), 0);
    }

    function test_failure_refundBeforeEnd_reverts() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 50e18);
        vm.prank(alice);
        vm.expectRevert(TokenSale.NotEnded.selector);
        sale.refund();
    }

    // ----------------------------------------------------------------------------------------
    // Fee-on-transfer payment token
    // ----------------------------------------------------------------------------------------

    function test_feeOnTransfer_creditsActualReceived() public {
        FeeOnTransferERC20 fotPay = new FeeOnTransferERC20("FOT", "FOT", 200); // 2% transfer fee
        TokenSale.SaleConfig memory cfg = _config(bytes32(0), 0, 0);
        cfg.paymentToken = address(fotPay);
        TokenSale sale = new TokenSale(cfg, seller, FEE_BPS, feeRecipient);
        saleToken.mint(address(sale), sale.saleTokensForHardCap());

        vm.warp(T0 + 200);
        fotPay.mint(alice, 200e18);
        vm.startPrank(alice);
        fotPay.approve(address(sale), 200e18);
        sale.buy(200e18, new bytes32[](0));
        vm.stopPrank();

        // 2% burned in transit => 196 actually received and credited
        uint256 received = 200e18 - (200e18 * 200) / 10_000;
        assertEq(sale.contributed(alice), received);
        assertEq(sale.raised(), received);
        assertEq(sale.purchased(alice), received * 2);
        assertEq(fotPay.balanceOf(address(sale)), received);

        // success path conservation: fee + proceeds == raised, both use actual balance
        vm.warp(uint256(endTime) + 1);
        uint256 raised = sale.raised();
        uint256 fee = (raised * FEE_BPS) / 10_000;
        vm.prank(seller);
        sale.withdrawProceeds();
        // transfers themselves also burn 2%, but accounted amounts are exact pre-transfer
        assertEq(fotPay.balanceOf(feeRecipient), fee - (fee * 200) / 10_000);
        assertEq(fotPay.balanceOf(seller), (raised - fee) - ((raised - fee) * 200) / 10_000);
    }

    // ----------------------------------------------------------------------------------------
    // Mutation sanity: fee split must be exact (raised - fee), and softcap branch must gate refunds
    // ----------------------------------------------------------------------------------------

    function test_mutation_feeSplitConservation() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 250e18);
        _buy(sale, bob, 250e18);
        uint256 raised = sale.raised();
        vm.warp(uint256(endTime) + 1);
        vm.prank(seller);
        sale.withdrawProceeds();
        // If the fee split were broken (e.g. proceeds = raised) this equality would fail.
        assertEq(payToken.balanceOf(seller) + payToken.balanceOf(feeRecipient), raised);
        assertGt(payToken.balanceOf(feeRecipient), 0);
    }

    function test_mutation_softCapExactlyMet_isSuccess() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, SOFT_CAP); // exactly soft cap => success (>=)
        vm.warp(uint256(endTime) + 1);
        assertTrue(sale.succeeded());
        assertFalse(sale.failed());
        // refund must revert on success
        vm.prank(alice);
        vm.expectRevert(TokenSale.SaleSucceeded.selector);
        sale.refund();
    }

    function test_mutation_softCapOneShort_isFailure() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, SOFT_CAP - 1);
        vm.warp(uint256(endTime) + 1);
        assertTrue(sale.failed());
        assertFalse(sale.succeeded());
        vm.prank(alice);
        vm.expectRevert(TokenSale.SaleFailed.selector);
        sale.claim();
    }

    // ----------------------------------------------------------------------------------------
    // Zero-token dust buy guard (hardening: a buy that rounds to 0 sale tokens must revert)
    // ----------------------------------------------------------------------------------------

    function _deployHighPrice() internal returns (TokenSale sale) {
        // price = 2e18 payment per 1e18 sale token => tokensFor(1 wei) = 1 * 1e18 / 2e18 = 0.
        TokenSale.SaleConfig memory cfg = _config(bytes32(0), 0, 0);
        cfg.price = 2e18;
        cfg.minPerWallet = 1; // allow a 1-wei contribution to reach the rounding edge
        sale = new TokenSale(cfg, seller, FEE_BPS, feeRecipient);
        saleToken.mint(address(sale), sale.saleTokensForHardCap());
    }

    function test_buy_dustRoundsToZeroTokens_reverts() public {
        TokenSale sale = _deployHighPrice();
        vm.warp(T0 + 200);
        payToken.mint(alice, 1);
        vm.startPrank(alice);
        payToken.approve(address(sale), 1);
        bytes32[] memory empty;
        // Regression: before the guard this silently took the 1-wei payment for 0 sale tokens.
        vm.expectRevert(TokenSale.ZeroAmount.selector);
        sale.buy(1, empty);
        vm.stopPrank();
        assertEq(sale.raised(), 0);
        assertEq(sale.contributed(alice), 0);
    }

    function test_buy_nonDustAtHighPrice_succeeds() public {
        TokenSale sale = _deployHighPrice();
        vm.warp(T0 + 200);
        _buy(sale, alice, 2e18); // tokensFor = 1e18, above the dust edge
        assertEq(sale.purchased(alice), 1e18);
    }

    // ----------------------------------------------------------------------------------------
    // claimFor: permissionless claim delivered to the buyer
    // ----------------------------------------------------------------------------------------

    function test_claimFor_deliversToBuyerNotCaller() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 100e18); // 200 sale tokens
        vm.warp(uint256(endTime) + 1);

        // bob (a stranger) triggers the claim; tokens go to alice, and bob's credit is unchanged.
        vm.prank(bob);
        sale.claimFor(alice);
        assertEq(saleToken.balanceOf(alice), 200e18);
        assertEq(saleToken.balanceOf(bob), 0);
        assertEq(sale.claimed(alice), 200e18);
        assertEq(sale.claimed(bob), 0);
    }

    function test_claimFor_thenSelfClaim_reverts() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 100e18);
        vm.warp(uint256(endTime) + 1);
        vm.prank(carol);
        sale.claimFor(alice);
        // alice already fully claimed via claimFor => her own claim now has nothing
        vm.prank(alice);
        vm.expectRevert(TokenSale.NothingToClaim.selector);
        sale.claim();
    }

    function test_claimFor_beforeEnd_reverts() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 100e18);
        vm.prank(bob);
        vm.expectRevert(TokenSale.NotEnded.selector);
        sale.claimFor(alice);
    }

    function test_claimFor_failedSale_reverts() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 50e18); // below soft cap
        vm.warp(uint256(endTime) + 1);
        vm.prank(bob);
        vm.expectRevert(TokenSale.SaleFailed.selector);
        sale.claimFor(alice);
    }

    function test_claimFor_respectsVesting() public {
        uint64 cliff = 10 days;
        uint64 duration = 100 days;
        TokenSale sale = _deploy(bytes32(0), cliff, duration);
        vm.warp(T0 + 200);
        _buy(sale, alice, 100e18); // 200 sale tokens
        uint256 total = sale.purchased(alice);
        vm.warp(uint256(endTime) + 1);
        // before cliff nothing is claimable, even via claimFor
        vm.prank(bob);
        vm.expectRevert(TokenSale.NothingToClaim.selector);
        sale.claimFor(alice);
        // halfway: claimFor delivers exactly the vested half to alice
        vm.warp(uint256(endTime) + duration / 2);
        vm.prank(bob);
        sale.claimFor(alice);
        assertEq(saleToken.balanceOf(alice), total / 2);
    }

    // ----------------------------------------------------------------------------------------
    // View set: saleState / refundable / userInfo
    // ----------------------------------------------------------------------------------------

    function test_saleState_transitions_success() public {
        TokenSale sale = _deployPublic();
        assertEq(uint256(sale.saleState()), uint256(TokenSale.SaleState.Pending));
        vm.warp(T0 + 200);
        assertEq(uint256(sale.saleState()), uint256(TokenSale.SaleState.Active));
        _buy(sale, alice, SOFT_CAP);
        vm.warp(uint256(endTime) + 1);
        assertEq(uint256(sale.saleState()), uint256(TokenSale.SaleState.Succeeded));
    }

    function test_saleState_transitions_failure() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, SOFT_CAP - 1);
        vm.warp(uint256(endTime) + 1);
        assertEq(uint256(sale.saleState()), uint256(TokenSale.SaleState.Failed));
    }

    function test_refundable_view_tracksState() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 50e18);
        // during the sale nothing is refundable yet
        assertEq(sale.refundable(alice), 0);
        vm.warp(uint256(endTime) + 1);
        assertEq(sale.refundable(alice), 50e18);
        vm.prank(alice);
        sale.refund();
        assertEq(sale.refundable(alice), 0); // consumed
    }

    function test_refundable_zeroOnSuccess() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, SOFT_CAP);
        vm.warp(uint256(endTime) + 1);
        assertEq(sale.refundable(alice), 0);
    }

    function test_userInfo_bundlesState() public {
        TokenSale sale = _deployPublic();
        vm.warp(T0 + 200);
        _buy(sale, alice, 100e18); // 200 sale tokens
        vm.warp(uint256(endTime) + 1);
        (uint256 c, uint256 p, uint256 cl, uint256 clm, uint256 rf) = sale.userInfo(alice);
        assertEq(c, 100e18);
        assertEq(p, 200e18);
        assertEq(cl, 0);
        assertEq(clm, 200e18); // fully claimable (no vesting)
        assertEq(rf, 0);
        vm.prank(alice);
        sale.claim();
        (,, cl, clm,) = sale.userInfo(alice);
        assertEq(cl, 200e18);
        assertEq(clm, 0);
    }

    // ----------------------------------------------------------------------------------------
    // Constructor validation
    // ----------------------------------------------------------------------------------------

    function test_constructor_rejectsBadConfig() public {
        TokenSale.SaleConfig memory cfg = _config(bytes32(0), 0, 0);
        cfg.softCap = HARD_CAP + 1; // soft > hard
        vm.expectRevert(TokenSale.InvalidConfig.selector);
        new TokenSale(cfg, seller, FEE_BPS, feeRecipient);

        cfg = _config(bytes32(0), 0, 0);
        vm.expectRevert(TokenSale.InvalidConfig.selector);
        new TokenSale(cfg, seller, 501, feeRecipient); // fee > max

        cfg = _config(bytes32(0), 20, 10); // cliff > duration
        vm.expectRevert(TokenSale.InvalidConfig.selector);
        new TokenSale(cfg, seller, FEE_BPS, feeRecipient);
    }
}
