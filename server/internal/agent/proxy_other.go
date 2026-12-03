//go:build !darwin && !windows

/**
 * 其他系统的系统代理读取占位实现（依赖环境变量与本地端口自动探测）。
 */
package agent

import "context"

/** systemProxy：非 macOS/Windows 平台返回空，交由本地端口探测 */
func systemProxy(context.Context) (proxyConfig, []int) {
	return proxyConfig{}, nil
}
