// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {TokenSaleFactory} from "../src/TokenSaleFactory.sol";

/// @notice Deploys {TokenSaleFactory}. Individual sales are NOT deployed here: sellers create their
///         own sale via `TokenSaleFactory.createSale(config)`, which owns the sale and wires it with
///         the factory's current fee config. See DEPLOY.md.
/// @dev Reads config from the environment:
///      - PRIVATE_KEY    (uint256) deployer key; the deployer becomes the factory owner.
///      - FEE_BPS        (uint256) protocol fee in basis points applied to successful raises
///                       (<= TokenSaleFactory.MAX_FEE_BPS == 500). Defaults to 0.
///      - FEE_RECIPIENT  (address) receives protocol fees and creation fees. Defaults to the deployer.
contract Deploy is Script {
    function run() external returns (TokenSaleFactory factory) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);

        uint16 feeBps = uint16(vm.envOr("FEE_BPS", uint256(0)));
        address feeRecipient = vm.envOr("FEE_RECIPIENT", deployer);

        vm.startBroadcast(deployerKey);
        factory = new TokenSaleFactory(feeBps, feeRecipient);
        vm.stopBroadcast();

        console2.log("TokenSaleFactory:", address(factory));
        console2.log("owner (deployer):", deployer);
        console2.log("feeBps:", feeBps);
        console2.log("feeRecipient:", feeRecipient);
    }
}
