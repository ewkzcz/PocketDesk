//go:build !darwin

/**
 * 非 macOS 平台暂不内置 OCR；图片和扫描 PDF 会返回不可读提示。
 */
package httpapi

import "errors"

func ocrText(string) (string, error) {
	return "", errors.New("当前系统暂不支持图片文字识别")
}

func pdfCoordsDarwin(string) ([]byte, error) {
	return nil, errors.New("unsupported")
}
