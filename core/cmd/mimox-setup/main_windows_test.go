package main

import (
	"archive/zip"
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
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

func TestInstallRoot(t *testing.T) {
	for in, want := range map[string]string{
		`D:\`:               `D:\MimoX`,
		`D:\Apps`:           `D:\Apps\MimoX`,
		`D:\Apps\mimox`:     `D:\Apps\mimox`,
		`C:\Users\me\Desk\`: `C:\Users\me\Desk\MimoX`,
	} {
		if got := installRoot(in); got != want {
			t.Errorf("installRoot(%q) = %q, want %q", in, got, want)
		}
	}
}

// Uninstalling removes only the listed files: anything else the user keeps
// in (or next to) the install folder stays (review 0.7.5 #1).
func TestUninstallKeepsOtherFiles(t *testing.T) {
	root := t.TempDir()
	dir := filepath.Join(root, "MimoX")
	ours := []string{"mimox.exe", `data\flutter_assets\a.txt`, "uninstall.exe"}
	for _, f := range ours {
		p := filepath.Join(dir, f)
		os.MkdirAll(filepath.Dir(p), 0o755)
		os.WriteFile(p, []byte("x"), 0o644)
	}
	os.WriteFile(filepath.Join(dir, manifestName), []byte(strings.Join(ours, "\r\n")), 0o644)
	theirs := []string{filepath.Join(dir, "my-notes.txt"), filepath.Join(dir, "data", "mine.bin"), filepath.Join(root, "neighbour.txt")}
	for _, p := range theirs {
		os.WriteFile(p, []byte("keep"), 0o644)
	}
	files, ok := installedFiles(dir)
	if !ok {
		t.Fatal("manifest not read")
	}
	script, err := removalScript(dir, files)
	if err != nil {
		t.Fatal(err)
	}
	if out, err := exec.Command("cmd.exe", "/c", script).CombinedOutput(); err != nil {
		t.Fatalf("%v %s", err, out)
	}
	for _, f := range ours {
		if _, err := os.Stat(filepath.Join(dir, f)); err == nil {
			t.Errorf("%s not removed", f)
		}
	}
	for _, p := range theirs {
		if _, err := os.Stat(p); err != nil {
			t.Errorf("%s was removed", p)
		}
	}
	// A folder that is not named MimoX and has no list: nothing is deleted.
	other := filepath.Join(root, "Apps")
	os.MkdirAll(other, 0o755)
	if _, ok := installedFiles(other); ok {
		t.Error("would delete from a folder without a list")
	}
}
