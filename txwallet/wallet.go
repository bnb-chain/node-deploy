// Package txwallet loads the local test account used by txbot and txblob.
package txwallet

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// Read loads the encrypted key and password, using the cluster's generated
// holder for either path that was omitted. Explicit paths stay relative to cwd.
func Read(keyFile, passwordFile string) ([]byte, string, error) {
	if keyFile == "" || passwordFile == "" {
		root, err := os.Getwd()
		if err != nil {
			return nil, "", err
		}
		switch filepath.Base(root) {
		case "txbot", "txblob":
			root = filepath.Dir(root)
		}
		holder := filepath.Join(root, ".local", "holder")
		if keyFile == "" {
			keyFile, err = generatedKey(filepath.Join(holder, "keystore"))
			if err != nil {
				return nil, "", err
			}
		}
		if passwordFile == "" {
			passwordFile = filepath.Join(holder, "password.txt")
		}
	}

	keyJSON, err := os.ReadFile(keyFile)
	if err != nil {
		return nil, "", fmt.Errorf("cannot read --keystore: %w", err)
	}
	password, err := os.ReadFile(passwordFile)
	if err != nil {
		return nil, "", fmt.Errorf("cannot read --password-file: %w", err)
	}
	return keyJSON, string(bytes.TrimRight(password, "\r\n")), nil
}

func generatedKey(dir string) (string, error) {
	entries, err := os.ReadDir(dir)
	if err != nil && !os.IsNotExist(err) {
		return "", err
	}
	var key string
	for _, entry := range entries {
		if !entry.Type().IsRegular() || !strings.HasPrefix(entry.Name(), "UTC--") {
			continue
		}
		if key != "" {
			return "", fmt.Errorf("multiple accounts in %s, specify --keystore", dir)
		}
		key = filepath.Join(dir, entry.Name())
	}
	if key == "" {
		return "", fmt.Errorf("no generated account in %s, run from the cluster repo after reset or specify --keystore and --password-file", dir)
	}
	return key, nil
}
