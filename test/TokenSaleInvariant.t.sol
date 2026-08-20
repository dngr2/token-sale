// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {TokenSale} from "../src/TokenSale.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

/// @notice Drives a single sale through its full lifecycle (buy / claim / refund / withdraw / warp),
///         tracking ghost totals used to assert payment and sale-token conservation.
contract SaleHandler is Test {
    TokenSale public sale;
    MockERC20 public saleToken;
    MockERC20 public payToken;
    address public seller;

    uint256 public funded;

    address[] public buyers;

    // Ghost accounting.
    uint256 public ghostPaidIn;
    uint256 public ghostRefunded;
    uint256 public ghostClaimed;
    uint256 public ghostProceedsToSeller;
    uint256 public ghostFeeToRecipient;
    uint256 public ghostSellerSaleWithdrawn;

    constructor(TokenSale sale_, MockERC20 saleToken_, MockERC20 payToken_, address seller_, uint256 funded_) {
        sale = sale_;
        saleToken = saleToken_;
        payToken = payToken_;
        seller = seller_;
        funded = funded_;
        buyers.push(makeAddr("h_alice"));
        buyers.push(makeAddr("h_bob"));
        buyers.push(makeAddr("h_carol"));
        buyers.push(makeAddr("h_dave"));
    }

    function buyersLength() external view returns (uint256) {
        return buyers.length;
    }

    function buyerAt(uint256 i) external view returns (address) {
        return buyers[i];
    }

    function _actor(uint256 seed) internal view returns (address) {
        return buyers[seed % buyers.length];
    }

    function buy(uint256 actorSeed, uint256 amount) external {
        address actor = _actor(actorSeed);
        amount = bound(amount, 1e18, sale.maxPerWallet());
        payToken.mint(actor, amount);

        uint256 before = payToken.balanceOf(address(sale));
        vm.startPrank(actor);
        payToken.approve(address(sale), amount);
        try sale.buy(amount, new bytes32[](0)) {
            ghostPaidIn += payToken.balanceOf(address(sale)) - before;
        } catch {}
        vm.stopPrank();
    }

    function claim(uint256 actorSeed) external {
        address actor = _actor(actorSeed);
        uint256 before = saleToken.balanceOf(actor);
        vm.prank(actor);
        try sale.claim() {
            ghostClaimed += saleToken.balanceOf(actor) - before;
        } catch {}
    }

    function claimFor(uint256 callerSeed, uint256 actorSeed) external {
        address caller = _actor(callerSeed);
        address actor = _actor(actorSeed);
        uint256 before = saleToken.balanceOf(actor);
        vm.prank(caller);
        try sale.claimFor(actor) {
            // Tokens always accrue to the buyer (actor), regardless of caller.
            ghostClaimed += saleToken.balanceOf(actor) - before;
        } catch {}
    }

    function refund(uint256 actorSeed) external {
        address actor = _actor(actorSeed);
        uint256 before = payToken.balanceOf(actor);
        vm.prank(actor);
        try sale.refund() {
            ghostRefunded += payToken.balanceOf(actor) - before;
        } catch {}
    }

    function withdrawProceeds() external {
        uint256 sellerBefore = payToken.balanceOf(seller);
        uint256 feeBefore = payToken.balanceOf(sale.feeRecipient());
        vm.prank(seller);
        try sale.withdrawProceeds() {
            ghostProceedsToSeller += payToken.balanceOf(seller) - sellerBefore;
            ghostFeeToRecipient += payToken.balanceOf(sale.feeRecipient()) - feeBefore;
        } catch {}
    }

    function withdrawSaleTokens() external {
        uint256 before = saleToken.balanceOf(seller);
        vm.prank(seller);
        try sale.withdrawSaleTokens() {
            ghostSellerSaleWithdrawn += saleToken.balanceOf(seller) - before;
        } catch {}
    }

    function warp(uint256 timeSeed) external {
        // Absolute warp bounded around the sale window so both success and failure states are reachable.
        uint256 lo = sale.startTime();
        uint256 hi = uint256(sale.endTime()) + 30 days;
        uint256 t = bound(timeSeed, lo, hi);
        if (t > block.timestamp) vm.warp(t);
    }
}

contract TokenSaleInvariantTest is Test {
    uint256 internal constant T0 = 1_000_000;

    TokenSale internal sale;
    MockERC20 internal saleToken;
    MockERC20 internal payToken;
    SaleHandler internal handler;

    address internal seller = makeAddr("inv_seller");
    address internal feeRecipient = makeAddr("inv_feeRecipient");
    uint256 internal funded;

    function setUp() public {
        vm.warp(T0);
        saleToken = new MockERC20("Sale", "SALE", 18);
        payToken = new MockERC20("Pay", "PAY", 18);

        TokenSale.SaleConfig memory cfg = TokenSale.SaleConfig({
            saleToken: address(saleToken),
            paymentToken: address(payToken),
            price: 0.5e18,
            softCap: 300e18,
            hardCap: 1000e18,
            minPerWallet: 1e18,
            maxPerWallet: 400e18,
            startTime: uint64(T0 + 100),
            endTime: uint64(T0 + 100 + 1 days),
            vestCliff: 2 days,
            vestDuration: 10 days,
            allowlistRoot: bytes32(0)
        });
        sale = new TokenSale(cfg, seller, 300, feeRecipient);
        funded = sale.saleTokensForHardCap();
        saleToken.mint(address(sale), funded);

        handler = new SaleHandler(sale, saleToken, payToken, seller, funded);
        vm.warp(T0 + 200); // inside the window to allow buys

        targetContract(address(handler));
    }

    /// @notice Payment conservation: everything paid in is either still held by the sale, refunded,
    ///         or released to the seller (proceeds) and fee recipient (fee).
    function invariant_paymentConservation() public view {
        assertEq(
            payToken.balanceOf(address(sale)) + handler.ghostRefunded() + handler.ghostProceedsToSeller()
                + handler.ghostFeeToRecipient(),
            handler.ghostPaidIn()
        );
    }

    /// @notice Sale-token conservation: funded == still held + claimed by buyers + recovered by seller.
    function invariant_saleTokenConservation() public view {
        assertEq(
            saleToken.balanceOf(address(sale)) + handler.ghostClaimed() + handler.ghostSellerSaleWithdrawn(), funded
        );
    }

    /// @notice A failed sale never lets anyone claim, and fee/proceeds are never released on failure.
    function invariant_failedSaleNothingClaimable() public view {
        if (sale.failed()) {
            uint256 n = handler.buyersLength();
            for (uint256 i; i < n; ++i) {
                assertEq(sale.claimable(handler.buyerAt(i)), 0);
            }
            assertEq(handler.ghostProceedsToSeller(), 0);
            assertEq(handler.ghostFeeToRecipient(), 0);
        }
    }

    /// @notice No buyer can ever be credited more sale tokens than they purchased, and the total
    ///         claimed across all buyers never exceeds the tokens actually sold.
    function invariant_noOverClaim() public view {
        uint256 n = handler.buyersLength();
        uint256 totalClaimed;
        for (uint256 i; i < n; ++i) {
            address b = handler.buyerAt(i);
            assertLe(sale.claimed(b), sale.purchased(b));
            totalClaimed += sale.claimed(b);
        }
        assertLe(totalClaimed, sale.soldTokens());
    }

    /// @notice `saleState()` agrees with the boolean settlement views at all times.
    function invariant_saleStateConsistent() public view {
        TokenSale.SaleState s = sale.saleState();
        if (s == TokenSale.SaleState.Succeeded) {
            assertTrue(sale.succeeded());
        } else if (s == TokenSale.SaleState.Failed) {
            assertTrue(sale.failed());
        } else {
            assertFalse(sale.hasEnded());
        }
    }

    /// @notice Fee/proceeds split is exact whenever proceeds have been released.
    function invariant_feeSplitExact() public view {
        if (handler.ghostProceedsToSeller() > 0 || handler.ghostFeeToRecipient() > 0) {
            uint256 raised = sale.raised();
            uint256 expectedFee = (raised * sale.feeBps()) / 10_000;
            assertEq(handler.ghostFeeToRecipient(), expectedFee);
            assertEq(handler.ghostProceedsToSeller(), raised - expectedFee);
        }
    }
}
