//go:build darwin

package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestPrepareServiceExecutable(t *testing.T) {
	exe := filepath.Join(t.TempDir(), "PocketDesk")
	if err := os.WriteFile(exe, []byte("binary"), 0o700); err != nil {
		t.Fatal(err)
	}
	serviceExe, err := prepareServiceExecutable(exe, filepath.Join(t.TempDir(), "data"))
	if err != nil {
		t.Fatal(err)
	}
	got, err := os.ReadFile(serviceExe)
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != "binary" {
		t.Fatalf("service content = %q", got)
	}
}
