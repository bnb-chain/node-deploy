package main

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/rand"
	"flag"
	"fmt"
	"log"
	"math/big"
	"os"
	"time"

	"github.com/ethereum/go-ethereum/accounts/keystore"
	"github.com/ethereum/go-ethereum/common"
	"github.com/ethereum/go-ethereum/core/types"
	"github.com/ethereum/go-ethereum/crypto/kzg4844"
	"github.com/ethereum/go-ethereum/ethclient"
	"github.com/ethereum/go-ethereum/params"
	"github.com/holiman/uint256"

	"github.com/consensys/gnark-crypto/ecc/bls12-381/fr"
	gokzg4844 "github.com/crate-crypto/go-kzg-4844"
)

// todo do the same for sending blob transaction

var (
	keyFile      = flag.String("keystore", "", "Path to an encrypted account JSON file")
	passwordFile = flag.String("password-file", "", "Path to the account password file")
	endpointFlag = flag.String("endpoint", "http://127.0.0.1:8545", "The endpoint of the chain")
	chainIdFlag  = flag.Int64("chainId", 714, "The chainId of the chain")
	chainId      *big.Int
)
var (
	emptyBlob          = kzg4844.Blob{}
	emptyBlobCommit, _ = kzg4844.BlobToCommitment(emptyBlob)
	emptyBlobProof, _  = kzg4844.ComputeBlobProof(emptyBlob, emptyBlobCommit)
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
			hash, err := sendBlobs(c, account.PrivateKey, account.Address, uint256.NewInt(1), nonce, true)
			if err != nil {
				fmt.Println(err)
				continue
			}
			fmt.Printf("send tx hash %s \n", hash)
		}
	}
}

func sendBlobs(client *ethclient.Client, key *ecdsa.PrivateKey, toAddr common.Address, value *uint256.Int, nonce uint64, withSidecar bool) (common.Hash, error) {
	tx := createNonEmptyBlobTxs(key, withSidecar, toAddr, value, nonce)

	err := client.SendTransaction(context.Background(), tx)
	if err != nil {
		return common.Hash{}, err
	}
	txhash := tx.Hash()
	return txhash, nil
}

func createEmptyBlobTx(key *ecdsa.PrivateKey, withSidecar bool, toAddr common.Address, value *uint256.Int, nonce uint64) *types.Transaction {
	sidecar := &types.BlobTxSidecar{
		Blobs:       []kzg4844.Blob{emptyBlob},
		Commitments: []kzg4844.Commitment{emptyBlobCommit},
		Proofs:      []kzg4844.Proof{emptyBlobProof},
	}
	blobtx := &types.BlobTx{
		ChainID:    uint256.NewInt(714),
		Nonce:      nonce,
		GasTipCap:  uint256.NewInt(10 * params.GWei),
		GasFeeCap:  uint256.NewInt(10 * params.GWei),
		Gas:        25000,
		To:         toAddr,
		Value:      value,
		Data:       nil,
		BlobFeeCap: uint256.NewInt(3 * params.GWei),
		BlobHashes: sidecar.BlobHashes(),
	}
	if withSidecar {
		blobtx.Sidecar = sidecar
	}
	signer := types.NewCancunSigner(blobtx.ChainID.ToBig())
	return types.MustSignNewTx(key, signer, blobtx)
}

func createNonEmptyBlobTxs(key *ecdsa.PrivateKey, withSidecar bool, toAddr common.Address, value *uint256.Int, nonce uint64) *types.Transaction {
	blob := randBlob()

	commitment, err := kzg4844.BlobToCommitment(blob)
	if err != nil {
		fmt.Println("error2: ", err)
	}
	proof, err := kzg4844.ComputeBlobProof(blob, commitment)
	if err != nil {
		fmt.Println("error3: ", err)
	}

	sidecar := &types.BlobTxSidecar{
		Blobs:       []kzg4844.Blob{blob},
		Commitments: []kzg4844.Commitment{commitment},
		Proofs:      []kzg4844.Proof{proof},
	}
	blobtx := &types.BlobTx{
		ChainID:    uint256.NewInt(714),
		Nonce:      nonce,
		GasTipCap:  uint256.NewInt(10 * params.GWei),
		GasFeeCap:  uint256.NewInt(10 * params.GWei),
		Gas:        25000,
		To:         toAddr,
		Value:      value,
		Data:       nil,
		BlobFeeCap: uint256.NewInt(3 * params.GWei),
		BlobHashes: sidecar.BlobHashes(),
	}
	if withSidecar {
		blobtx.Sidecar = sidecar
	}
	signer := types.NewCancunSigner(blobtx.ChainID.ToBig())
	return types.MustSignNewTx(key, signer, blobtx)
}

func randBlob() kzg4844.Blob {
	var blob kzg4844.Blob
	for i := 0; i < len(blob); i += gokzg4844.SerializedScalarSize {
		fieldElementBytes := randFieldElement()
		copy(blob[i:i+gokzg4844.SerializedScalarSize], fieldElementBytes[:])
	}
	return blob
}

func randFieldElement() [32]byte {
	bytes := make([]byte, 32)
	_, err := rand.Read(bytes)
	if err != nil {
		panic("failed to get random field element")
	}
	var r fr.Element
	r.SetBytes(bytes)

	return gokzg4844.SerializeScalar(r)
}
