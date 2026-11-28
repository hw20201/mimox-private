package main

import (
	"archive/zip"
	"bytes"
	"os"
	"path/filepath"
	"testing"
)

func TestExtract(t *testing.T) {
	var b bytes.Buffer
	w := zip.NewWriter(&b)
	for name, body := range map[string]string{"mimox.exe": "exe", "data/flutter_assets/a.txt": "a", "../evil.txt": "x"} {
		f, _ := w.Create(name)
		f.Write([]byte(body))
	}
	w.Close()
	zr, err := zip.NewReader(bytes.NewReader(b.Bytes()), int64(b.Len()))
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	bad := 0
	for _, f := range zr.File {
		if err := extract(f, dir); err != nil {
			bad++
		}
	}
	if bad != 1 {
		t.Fatalf("path escape not refused (%d errors)", bad)
	}
	if got, _ := os.ReadFile(filepath.Join(dir, "data", "flutter_assets", "a.txt")); string(got) != "a" {
		t.Fatalf("nested file: %q", got)
	}
	if _, err := os.Stat(filepath.Join(filepath.Dir(dir), "evil.txt")); err == nil {
		t.Fatal("wrote outside the install folder")
	}
	// Reinstall over existing files works (rename over).
	for _, f := range zr.File {
		if f.Name == "mimox.exe" {
			if err := extract(f, dir); err != nil {
				t.Fatal(err)
			}
		}
	}
}

// Windows PowerShell's Compress-Archive writes "data\flutter_assets\" style
// names (backslashes, folder entries too); an earlier failed install may
// have left a file where a folder belongs.
func TestExtractBackslashNames(t *testing.T) {
	var b bytes.Buffer
	w := zip.NewWriter(&b)
	for _, e := range []struct{ name, body string }{
		{`data\`, ""},
		{`data\flutter_assets\`, ""},
		{`data\flutter_assets\assets\`, ""},
		{`data\flutter_assets\assets\x.txt`, "x"},
		{`mimox.exe`, "exe"},
	} {
		f, _ := w.CreateHeader(&zip.FileHeader{Name: e.name})
		f.Write([]byte(e.body))
	}
	w.Close()
	zr, _ := zip.NewReader(bytes.NewReader(b.Bytes()), int64(b.Len()))
	dir := t.TempDir()
	// What the broken 0.7.0 setup left behind: a file named like a folder.
	os.MkdirAll(filepath.Join(dir, "data"), 0o755)
	os.WriteFile(filepath.Join(dir, "data", "flutter_assets"), nil, 0o644)
	for _, f := range zr.File {
		if err := extract(f, dir); err != nil {
			t.Fatalf("%s: %v", f.Name, err)
		}
	}
	if got, _ := os.ReadFile(filepath.Join(dir, "data", "flutter_assets", "assets", "x.txt")); string(got) != "x" {
		t.Fatalf("nested file: %q", got)
	}
}

// With MIMOX_PAYLOAD (a zip made like tools/build_installer.ps1 makes it)
// and MIMOX_RELEASE (the folder it was made from): everything comes out
// byte for byte.
func TestRealPayload(t *testing.T) {
	zipPath, relDir := os.Getenv("MIMOX_PAYLOAD"), os.Getenv("MIMOX_RELEASE")
	if zipPath == "" || relDir == "" {
		t.Skip("MIMOX_PAYLOAD / MIMOX_RELEASE not set")
	}
	zr, err := zip.OpenReader(zipPath)
	if err != nil {
		t.Fatal(err)
	}
	defer zr.Close()
	dir := t.TempDir()
	for _, f := range zr.File {
		if err := extract(f, dir); err != nil {
			t.Fatalf("%s: %v", f.Name, err)
		}
	}
	n := 0
	err = filepath.Walk(relDir, func(p string, fi os.FileInfo, err error) error {
		if err != nil || fi.IsDir() {
			return err
		}
		rel, _ := filepath.Rel(relDir, p)
		want, _ := os.ReadFile(p)
		got, err := os.ReadFile(filepath.Join(dir, rel))
		if err != nil || !bytes.Equal(got, want) {
			t.Errorf("%s differs or is missing", rel)
		}
		n++
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("%d files match", n)
}
