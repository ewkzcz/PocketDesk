//go:build windows

/**
 * Windows 系统代理读取：读取当前用户 Internet Settings 注册表项中启用的代理与 PAC 地址。
 */
package agent

import (
	"context"

	"golang.org/x/sys/windows/registry"
)

/** systemProxy：读取 Windows 当前用户系统代理设置 */
func systemProxy(context.Context) (proxyConfig, []int) {
	// 1、打开 Internet Settings 注册表键
	k, err := registry.OpenKey(registry.CURRENT_USER, `Software\Microsoft\Windows\CurrentVersion\Internet Settings`, registry.QUERY_VALUE)
	if err != nil {
		return proxyConfig{}, nil
	}
	defer k.Close()

	// 2、PAC 地址即便 ProxyEnable 为 0 也可能启用，提取本机 PAC 端口用于辅助探测
	var extra []int
	if pac, _, err := k.GetStringValue("AutoConfigURL"); err == nil {
		if p := pacLocalPort(pac); p > 0 {
			extra = append(extra, p)
		}
	}

	// 3、ProxyEnable 为 1 时解析 ProxyServer 与 ProxyOverride
	enabled, _, err := k.GetIntegerValue("ProxyEnable")
	if err != nil || enabled != 1 {
		return proxyConfig{}, extra
	}
	server, _, err := k.GetStringValue("ProxyServer")
	if err != nil {
		return proxyConfig{}, extra
	}
	override, _, _ := k.GetStringValue("ProxyOverride")
	return parseWindowsProxy(server, override), extra
}
