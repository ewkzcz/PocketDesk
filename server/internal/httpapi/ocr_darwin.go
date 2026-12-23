//go:build darwin

/**
 * macOS 图片 / 扫描件 OCR：优先使用随 App 打包的 pd-ocr，开发环境再用 swiftc 现场编译并缓存。
 */
package httpapi

import (
	"bytes"
	"context"
	_ "embed"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

//go:embed ocr.swift
var ocrSwiftSource []byte

var (
	ocrOnce sync.Once
	ocrBin  string
	ocrErr  error
)

/** ocrText：识别图片或扫描 PDF 的文字，返回纯文本 */
func ocrText(abs string) (string, error) {
	bin, err := ensureOCRBinary()
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 120*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, bin, abs)
	var out, errOut bytes.Buffer
	cmd.Stdout = &out
	cmd.Stderr = &errOut
	if err := cmd.Run(); err != nil {
		if ctx.Err() != nil {
			return "", errors.New("OCR 识别超时")
		}
		return "", err
	}
	return strings.TrimSpace(out.String()), nil
}

/** pdfCoordsDarwin：调用 macOS PDFKit 提取 PDF 每页精确字框 JSON */
func pdfCoordsDarwin(abs string) ([]byte, error) {
	bin, err := ensureOCRBinary()
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, bin, "--coords", abs)
	var out bytes.Buffer
	cmd.Stdout = &out
	if err := cmd.Run(); err != nil {
		return nil, err
	}
	return out.Bytes(), nil
}

func ensureOCRBinary() (string, error) {
	ocrOnce.Do(func() {
		if p := strings.TrimSpace(os.Getenv("POCKETDESK_OCR")); p != "" {
			ocrBin = p
			return
		}
		if exe, err := os.Executable(); err == nil {
			for _, cand := range []string{
				filepath.Join(filepath.Dir(exe), "pd-ocr"),
				filepath.Join(filepath.Dir(exe), "..", "Resources", "pd-ocr"),
			} {
				if st, err := os.Stat(cand); err == nil && !st.IsDir() {
					ocrBin = cand
					return
				}
			}
		}
		cache, err := os.UserCacheDir()
		if err != nil {
			ocrErr = err
			return
		}
		dir := filepath.Join(cache, "PocketDesk")
		if err := os.MkdirAll(dir, 0o700); err != nil {
			ocrErr = err
			return
		}
		bin := filepath.Join(dir, "pd-ocr-v2")
		if st, err := os.Stat(bin); err == nil && !st.IsDir() {
			ocrBin = bin
			return
		}
		swift, err := exec.LookPath("swiftc")
		if err != nil {
			ocrErr = errors.New("当前电脑缺少 OCR 组件")
			return
		}
		src := filepath.Join(dir, "pd-ocr-v2.swift")
		if err := os.WriteFile(src, ocrSwiftSource, 0o600); err != nil {
			ocrErr = err
			return
		}
		var build bytes.Buffer
		cmd := exec.Command(swift, "-O", "-framework", "Vision", "-framework", "PDFKit", "-framework", "AppKit", "-o", bin, src)
		cmd.Stdout = &build
		cmd.Stderr = &build
		if err := cmd.Run(); err != nil {
			ocrErr = errors.New("OCR 组件初始化失败")
			return
		}
		ocrBin = bin
	})
	return ocrBin, ocrErr
}
