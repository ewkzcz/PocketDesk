//go:build !darwin

/**
 * 非 macOS 平台没有 textutil，旧版 Office 文档继续走原有文本提取。
 */
package httpapi

import "errors"

func textutilSource(string) ([]byte, error) {
	return nil, errors.New("当前系统不支持 textutil")
}
