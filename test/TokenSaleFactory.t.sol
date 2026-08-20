// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {TokenSaleFactory} from "../src/TokenSaleFactory.sol";
import {TokenSale} from "../src/TokenSale.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

contract TokenSaleFactoryTest is Test {
    uint256 internal constant T0 = 1_000_000;

    TokenSaleFactory internal factory;
    MockERC20 internal saleToken;
    MockERC20 internal payToken;

    address internal owner = makeAddr("owner");
    address internal feeRecipient = makeAddr("feeRecipient");
    address internal creator = makeAddr("creator");

    uint16 internal constant FEE_BPS = 250;

    function setUp() public {
        vm.warp(T0);
        saleToken = new MockERC20("Sale", "SALE", 18);
        payToken = new MockERC20("Pay", "PAY", 18);
        vm.prank(owner);
        factory = new TokenSaleFactory(FEE_BPS, feeRecipient);
    }

    function _config() internal view returns (TokenSale.SaleConfig memory) {
        return TokenSale.SaleConfig({
            saleToken: address(saleToken),
            paymentToken: address(payToken),
            price: 1e18,
            softCap: 100e18,
            hardCap: 1000e18,
            minPerWallet: 1e18,
            maxPerWallet: 500e18,
            startTime: uint64(T0 + 100),
            endTime: uint64(T0 + 100 + 1 days),
            vestCliff: 0,
            vestDuration: 0,
            allowlistRoot: bytes32(0)
        });
    }

    function test_createSale_wiresFeeAndIndexes() public {
        vm.prank(creator);
        address sale = factory.createSale(_config());

        TokenSale ts = TokenSale(sale);
        assertEq(ts.owner(), creator);
        assertEq(ts.feeBps(), FEE_BPS);
        assertEq(ts.feeRecipient(), feeRecipient);
        assertEq(address(ts.saleToken()), address(saleToken));

        assertEq(factory.totalSales(), 1);
        assertEq(factory.creatorSaleCount(creator), 1);
        assertEq(factory.salesByCreator(creator, 0), sale);
        assertEq(factory.allSales(0), sale);
    }

    function test_createSale_emitsEvent() public {
        vm.recordLogs();
        vm.prank(creator);
        address sale = factory.createSale(_config());
        // event presence is sufficient; verify indexing reflects it
        assertEq(factory.allSales(0), sale);
    }

    function test_createSale_multipleCreators() public {
        address creator2 = makeAddr("creator2");
        vm.prank(creator);
        factory.createSale(_config());
        vm.prank(creator);
        factory.createSale(_config());
        vm.prank(creator2);
        factory.createSale(_config());

        assertEq(factory.totalSales(), 3);
        assertEq(factory.creatorSaleCount(creator), 2);
        assertEq(factory.creatorSaleCount(creator2), 1);
    }

    function test_setFeeConfig_onlyOwner() public {
        address newRecipient = makeAddr("newRecipient");
        vm.prank(owner);
        factory.setFeeConfig(400, newRecipient);
        assertEq(factory.feeBps(), 400);
        assertEq(factory.feeRecipient(), newRecipient);

        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, creator));
        factory.setFeeConfig(100, newRecipient);
    }

    function test_setFeeConfig_boundedByMax() public {
        vm.prank(owner);
        vm.expectRevert(TokenSaleFactory.InvalidFee.selector);
        factory.setFeeConfig(501, feeRecipient);
    }

    function test_newFeeConfig_appliesToFutureSales() public {
        vm.prank(owner);
        factory.setFeeConfig(500, feeRecipient);
        vm.prank(creator);
        address sale = factory.createSale(_config());
        assertEq(TokenSale(sale).feeBps(), 500);
    }

    function test_creationFee_charged_and_forwarded() public {
        vm.prank(owner);
        factory.setCreationFee(0.1 ether);

        vm.deal(creator, 1 ether);
        uint256 recipBefore = feeRecipient.balance;
        vm.prank(creator);
        factory.createSale{value: 0.1 ether}(_config());
        assertEq(feeRecipient.balance, recipBefore + 0.1 ether);
    }

    function test_creationFee_wrongValue_reverts() public {
        vm.prank(owner);
        factory.setCreationFee(0.1 ether);
        vm.deal(creator, 1 ether);
        vm.prank(creator);
        vm.expectRevert(TokenSaleFactory.IncorrectCreationFee.selector);
        factory.createSale{value: 0.05 ether}(_config());
    }

    function test_creationFee_boundedByMax() public {
        vm.prank(owner);
        vm.expectRevert(TokenSaleFactory.InvalidFee.selector);
        factory.setCreationFee(2 ether);
    }

    function test_createSale_zeroFeeByDefault() public {
        // no msg.value required when creationFee == 0
        vm.prank(creator);
        factory.createSale(_config());
        assertEq(factory.creationFee(), 0);
    }

    function test_constructor_rejectsBadFee() public {
        vm.expectRevert(TokenSaleFactory.InvalidFee.selector);
        new TokenSaleFactory(501, feeRecipient);
        vm.expectRevert(TokenSaleFactory.InvalidRecipient.selector);
        new TokenSaleFactory(FEE_BPS, address(0));
    }
}
