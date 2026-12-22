module air-drops

require (
	github.com/bnb-chain/node-deploy/txwallet v0.0.0
	github.com/ethereum/go-ethereum v1.10.3
)

replace github.com/bnb-chain/node-deploy/txwallet => ../txwallet

go 1.15
