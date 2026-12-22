package txwallet

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestRead(t *testing.T) {
	root := t.TempDir()
	cwd, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	chdir := func(dir string) {
		t.Helper()
		if err := os.Chdir(dir); err != nil {
			t.Fatal(err)
		}
	}
	t.Cleanup(func() { chdir(cwd) })
	chdir(root)
	write := func(name, data string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(name), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(name, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
	}
	check := func(keyPath, passwordPath, wantKey, wantPassword string) {
		t.Helper()
		key, password, err := Read(keyPath, passwordPath)
		if err != nil || string(key) != wantKey || password != wantPassword {
			t.Fatalf("unexpected wallet selection for %q and %q, error %v", keyPath, passwordPath, err)
		}
	}

	write("custom.json", "custom")
	write("custom.txt", "override\n")
	check("custom.json", "custom.txt", "custom", "override")
	if _, _, err := Read("", ""); err == nil || !strings.Contains(err.Error(), "--keystore") {
		t.Fatalf("expected guidance for missing holder, got %v", err)
	}

	const dir = ".local/holder/keystore/"
	write(dir+"UTC--first", "generated")
	write(dir+".metadata", "ignored")
	if _, _, err := Read("", ""); err == nil || !strings.Contains(err.Error(), "--password-file") {
		t.Fatalf("expected missing password error, got %v", err)
	}
	write(".local/holder/password.txt", "generated password\r\n")
	check("", "", "generated", "generated password")
	check("custom.json", "", "custom", "generated password")
	check("", "custom.txt", "generated", "override")
	for _, tool := range []string{"txbot", "txblob"} {
		write(tool+"/other.txt", "other")
		chdir(tool)
		check("", "", "generated", "generated password")
		check("", "other.txt", "generated", "other")
		chdir(root)
	}

	write(dir+"UTC--second", "second")
	if _, _, err := Read("", ""); err == nil || !strings.Contains(err.Error(), "multiple") {
		t.Fatalf("expected ambiguous keystore error, got %v", err)
	}
	check(dir+"UTC--second", "", "second", "generated password")
}
