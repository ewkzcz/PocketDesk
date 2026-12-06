//go:build darwin

/**
 * macOS 自带 textutil：把旧版 Word、RTF、ODT 转成纯文本，供文档问答使用。
 */
package httpapi

import (
	"context"
	"os/exec"
	"time"
)

func textutilSource(abs string) ([]byte, error) {
	bin, err := exec.LookPath("textutil")
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	return exec.CommandContext(ctx, bin, "-convert", "txt", "-stdout", abs).Output()
}
