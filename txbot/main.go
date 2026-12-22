package main

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"flag"
	"fmt"
	"log"
	"math/big"
	"os"
	"time"

	"github.com/ethereum/go-ethereum/accounts/keystore"
	"github.com/ethereum/go-ethereum/common"
	"github.com/ethereum/go-ethereum/core/types"
	"github.com/ethereum/go-ethereum/ethclient"
	"github.com/ethereum/go-ethereum/params"
)

var (
	keyFile      = flag.String("keystore", "", "Path to an encrypted account JSON file")
	passwordFile = flag.String("password-file", "", "Path to the account password file")
	endpointFlag = flag.String("endpoint", "http://127.0.0.1:8545", "The endpoint of the chain")
	chainIdFlag  = flag.Int64("chainId", 714, "The chainId of the chain")
	chainId      *big.Int
)

func main() {
	flag.Parse()
	if *keyFile == "" || *passwordFile == "" {
		log.Fatal("both --keystore and --password-file are required")
	}
	keyJSON, err := os.ReadFile(*keyFile)
	if err != nil {
		log.Fatal(err)
	}
	password, err := os.ReadFile(*passwordFile)
	if err != nil {
		log.Fatal(err)
	}
	account, err := keystore.DecryptKey(keyJSON, string(bytes.TrimRight(password, "\r\n")))
	if err != nil {
		log.Fatal("cannot unlock transaction keystore")
	}

	chainId = big.NewInt(*chainIdFlag)
	c, err := ethclient.Dial(*endpointFlag)
	if err != nil {
		log.Fatal("cannot connect to the RPC endpoint")
	}
	t := time.NewTicker(200 * time.Millisecond)
	for {
		select {
		case <-t.C:
			nonce, err := c.PendingNonceAt(context.Background(), account.Address)
			if err != nil {
				fmt.Println(err)
				continue
			}
			hash, err := sendEther(c, account.PrivateKey, account.Address, big.NewInt(1), nonce)
			if err != nil {
				fmt.Println(err)
				continue
			}
			fmt.Printf("send tx hash %s \n", hash)
		}
	}
}

func sendEther(client *ethclient.Client, key *ecdsa.PrivateKey, toAddr common.Address, value *big.Int, nonce uint64) (common.Hash, error) {
	gasLimit := uint64(3e4)
	gasPrice := big.NewInt(params.GWei * 10)

	tx := types.NewTransaction(nonce, toAddr, value, gasLimit, gasPrice, nil)
	signedTx, err := types.SignTx(tx, types.NewEIP155Signer(chainId), key)
	if err != nil {
		return common.Hash{}, err
	}
	err = client.SendTransaction(context.Background(), signedTx)
	if err != nil {
		return common.Hash{}, err
	}
	txhash := signedTx.Hash()
	return txhash, nil
}
