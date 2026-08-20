// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice In-test Merkle tree builder using OZ-compatible commutative (sorted-pair) hashing and
///         odd-node promotion. Matches on-chain verification in {MerkleProof.verify}.
library MerkleLib {
    function hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    /// @dev Leaves must already be hashed (e.g. keccak256(abi.encodePacked(account))).
    function getRoot(bytes32[] memory leaves) internal pure returns (bytes32) {
        require(leaves.length > 0, "no leaves");
        bytes32[] memory layer = leaves;
        while (layer.length > 1) {
            layer = nextLayer(layer);
        }
        return layer[0];
    }

    function getProof(bytes32[] memory leaves, uint256 index) internal pure returns (bytes32[] memory) {
        require(index < leaves.length, "bad index");
        bytes32[] memory proof = new bytes32[](64);
        uint256 count;
        bytes32[] memory layer = leaves;
        uint256 idx = index;
        while (layer.length > 1) {
            if (idx % 2 == 0) {
                if (idx + 1 < layer.length) {
                    proof[count++] = layer[idx + 1];
                }
            } else {
                proof[count++] = layer[idx - 1];
            }
            idx /= 2;
            layer = nextLayer(layer);
        }
        bytes32[] memory trimmed = new bytes32[](count);
        for (uint256 i; i < count; ++i) {
            trimmed[i] = proof[i];
        }
        return trimmed;
    }

    function nextLayer(bytes32[] memory layer) private pure returns (bytes32[] memory) {
        uint256 n = (layer.length + 1) / 2;
        bytes32[] memory next = new bytes32[](n);
        for (uint256 i; i < layer.length; i += 2) {
            if (i + 1 < layer.length) {
                next[i / 2] = hashPair(layer[i], layer[i + 1]);
            } else {
                next[i / 2] = layer[i];
            }
        }
        return next;
    }
}
