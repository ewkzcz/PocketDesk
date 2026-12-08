//go:build !windows

package workspace

import (
	"os"
	"path/filepath"
	"testing"
)

func TestCopyPathForCrossDeviceTrash(t *testing.T) {
	root := t.TempDir()
	src := filepath.Join(root, "src")
	mkTree(t, src, map[string]string{"a.txt": "hello", "sub/b.js": "console.log(1)"})
	if err := os.Symlink(filepath.Join(src, "a.txt"), filepath.Join(src, "link.txt")); err != nil {
		t.Fatal(err)
	}
	dst := filepath.Join(root, "dst")
	if err := copyPath(src, dst); err != nil {
		t.Fatal(err)
	}
	for _, rel := range []string{"a.txt", "sub/b.js"} {
		got, err := os.ReadFile(filepath.Join(dst, filepath.FromSlash(rel)))
		if err != nil {
			t.Fatal(err)
		}
		want, _ := os.ReadFile(filepath.Join(src, filepath.FromSlash(rel)))
		if string(got) != string(want) {
			t.Fatalf("复制内容不一致 %s: %q != %q", rel, got, want)
		}
	}
	link, err := os.Readlink(filepath.Join(dst, "link.txt"))
	if err != nil || link != filepath.Join(src, "a.txt") {
		t.Fatalf("软链接未保留: %q %v", link, err)
	}
}
