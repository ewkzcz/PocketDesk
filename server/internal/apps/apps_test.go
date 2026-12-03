/**
 * 软件检索验证：按名称匹配、空关键字排序与只允许启动清单内的软件。
 */
package apps

import (
	"testing"
)

func TestSearchAndOpenValidation(t *testing.T) {
	orig := scanApps
	scanApps = func() []App {
		return []App{
			{Name: "Visual Studio Code", Path: "/Applications/Code.app"},
			{Name: "WeChat", Path: "/Applications/WeChat.app"},
		}
	}
	reset()
	defer func() {
		scanApps = orig
		reset()
	}()

	if got := Search("code", 10); len(got) != 1 || got[0].Name != "Visual Studio Code" {
		t.Fatalf("搜索 code 结果异常: %+v", got)
	}
	if got := Search("", 10); len(got) != 2 {
		t.Fatalf("空关键字应列出全部: %+v", got)
	}
	if err := Open("/bin/sh"); err == nil {
		t.Fatal("应拒绝请求清单之外的路径")
	}
	if err := Open(""); err == nil {
		t.Fatal("空路径应报错")
	}
}
