//go:build darwin

/**
 * macOS 系统代理读取：通过 scutil --proxy 获取系统当前启用的 HTTP/HTTPS/SOCKS 代理与 PAC 地址。
 */
package agent

import (
	"context"
	"os/exec"
)

/** systemProxy：读取 macOS 系统代理设置 */
func systemProxy(ctx context.Context) (proxyConfig, []int) {
	out, err := exec.CommandContext(ctx, "scutil", "--proxy").Output()
	if err != nil {
		return proxyConfig{}, nil
	}
	return parseScutilProxy(string(out))
}
