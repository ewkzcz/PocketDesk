package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"encoding/xml"
	"errors"
	"math"
	"os"
	"os/exec"
	"path"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/jh125486/pdf"

	"github.com/ewkzcz/pocketdesk/server/internal/store"
)

type pdfGlyphBox struct {
	X        float64
	Y        float64
	W        float64
	FontSize float64
}

type pdfPageCoordIndex struct {
	Page     int
	LLX      float64
	LLY      float64
	Width    float64
	Height   float64
	Rotate   int
	NormText string
	Glyphs   []pdfGlyphBox
}

type pdfDocCoordIndex struct {
	Pages []pdfPageCoordIndex
}

type pdfCoordHit struct {
	Pos   store.AnnotationPosition
	Score int
}

var pdfCoordCache = struct {
	mu    sync.Mutex
	order []string
	items map[string]*pdfDocCoordIndex
}{
	items: map[string]*pdfDocCoordIndex{},
}

func pdfFindInheritedKey(v pdf.Value, key string) pdf.Value {
	cur := v
	for i := 0; i < 16 && !cur.IsNull(); i++ {
		if val := cur.Key(key); !val.IsNull() {
			return val
		}
		cur = cur.Key("Parent")
	}
	return pdf.Value{}
}

func pdfPageBox(p pdf.Page) (llx, lly, width, height float64, rotate int) {
	llx, lly, width, height = 0, 0, 612, 792
	box := pdfFindInheritedKey(p.V, "CropBox")
	if box.IsNull() || box.Kind() != pdf.Array || box.Len() < 4 {
		box = pdfFindInheritedKey(p.V, "MediaBox")
	}
	if !box.IsNull() && box.Kind() == pdf.Array && box.Len() >= 4 {
		x0 := box.Index(0).Float64()
		y0 := box.Index(1).Float64()
		x1 := box.Index(2).Float64()
		y1 := box.Index(3).Float64()
		if x1 > x0 && y1 > y0 {
			llx, lly, width, height = x0, y0, x1-x0, y1-y0
		} else if x0 > x1 && y0 > y1 {
			llx, lly, width, height = x1, y1, x0-x1, y0-y1
		}
	}
	if rotVal := pdfFindInheritedKey(p.V, "Rotate"); !rotVal.IsNull() {
		rot := int(rotVal.Int64())
		if rot == 0 && rotVal.Float64() != 0 {
			rot = int(math.Round(rotVal.Float64()))
		}
		rotate = ((rot % 360) + 360) % 360
	}
	return llx, lly, width, height, rotate
}

func pdfToNormalized(g pdfGlyphBox, p pdfPageCoordIndex) (float64, float64) {
	fs := g.FontSize
	if fs <= 0 {
		fs = 12
	}
	w := g.W
	if w <= 0 {
		w = fs * 0.5
	}
	ux := (g.X + w - p.LLX) / p.Width
	uy := 1.0 - (g.Y+0.65*fs-p.LLY)/p.Height
	nx, ny := ux, uy
	switch p.Rotate {
	case 90:
		nx, ny = 1.0-uy, ux
	case 180:
		nx, ny = 1.0-ux, 1.0-uy
	case 270:
		nx, ny = uy, 1.0-ux
	}
	nx = math.Max(0.015, math.Min(0.985, nx))
	ny = math.Max(0.015, math.Min(0.985, ny))
	return math.Round(nx*10000) / 10000, math.Round(ny*10000) / 10000
}

func stripSpaceLower(s string) string {
	var b strings.Builder
	b.Grow(len(s))
	for _, r := range s {
		if unicode.IsSpace(r) {
			continue
		}
		b.WriteRune(unicode.ToLower(r))
	}
	return b.String()
}

func buildPDFPageIndex(pageNum int, page pdf.Page) pdfPageCoordIndex {
	llx, lly, pw, ph, rot := pdfPageBox(page)
	rawText := page.Content().Text
	out := pdfPageCoordIndex{
		Page:   pageNum,
		LLX:    llx,
		LLY:    lly,
		Width:  pw,
		Height: ph,
		Rotate: rot,
	}
	if len(rawText) == 0 {
		return out
	}

	// 按视觉阅读行序（Y 从上到下、同行容差内 X 从左到右）重排，确保跨字框切片连续匹配。
	ordered := make([]pdf.Text, 0, len(rawText))
	for _, t := range rawText {
		if strings.TrimSpace(t.S) == "" {
			continue
		}
		ordered = append(ordered, t)
	}
	sort.SliceStable(ordered, func(i, j int) bool {
		fi := math.Abs(ordered[i].FontSize)
		if fi <= 0 {
			fi = 12
		}
		fj := math.Abs(ordered[j].FontSize)
		if fj <= 0 {
			fj = 12
		}
		tol := math.Max(fi, fj) * 0.45
		if math.Abs(ordered[i].Y-ordered[j].Y) <= tol {
			return ordered[i].X < ordered[j].X
		}
		return ordered[i].Y > ordered[j].Y
	})

	var norm strings.Builder
	norm.Grow(len(ordered) * 2)
	glyphs := make([]pdfGlyphBox, 0, len(ordered))
	lastX := math.NaN()
	lastY := math.NaN()
	lastEnd := math.NaN()
	for _, t := range ordered {
		fs := math.Abs(t.FontSize)
		if fs <= 0 {
			fs = 12
		}
		// 过滤异常 CTM 映射出页面范围的坐标，防止全部被截断挤压到顶部一行
		if t.Y < lly-fs*2 || t.Y > lly+ph+fs*2 || t.X < llx-fs*4 || t.X > llx+pw+fs*4 {
			continue
		}
		runes := []rune(t.S)
		nonSpace := 0
		for _, r := range runes {
			if !unicode.IsSpace(r) {
				nonSpace++
			}
		}
		if nonSpace == 0 {
			continue
		}
		baseX := t.X
		wPer := t.W / float64(nonSpace)
		if wPer <= 0 {
			firstR := runes[0]
			scale := 0.95
			if firstR < 128 {
				scale = 0.55
			}
			wPer = fs * scale
			// 修复部分 CIDFont 字符宽度为 0 导致整行所有字堆积在同一个 X 坐标的问题
			if !math.IsNaN(lastY) && math.Abs(t.Y-lastY) <= fs*0.35 && math.Abs(t.X-lastX) < 0.05 && lastEnd > baseX {
				baseX = math.Min(llx+pw-wPer, lastEnd)
			}
		}
		idx := 0
		for _, r := range runes {
			if unicode.IsSpace(r) {
				continue
			}
			gx := baseX + float64(idx)*wPer
			norm.WriteRune(unicode.ToLower(r))
			glyphs = append(glyphs, pdfGlyphBox{
				X:        gx,
				Y:        t.Y,
				W:        wPer,
				FontSize: fs,
			})
			idx++
		}
		lastX = t.X
		lastY = t.Y
		lastEnd = baseX + float64(idx)*wPer
	}
	out.NormText = norm.String()
	out.Glyphs = glyphs
	return out
}

func parsePDFCoordsDarwin(raw []byte) (*pdfDocCoordIndex, error) {
	if len(bytes.TrimSpace(raw)) == 0 {
		return nil, errors.New("empty darwin coords")
	}
	var doc struct {
		Pages []struct {
			Page     int         `json:"page"`
			LLX      float64     `json:"llx"`
			LLY      float64     `json:"lly"`
			Width    float64     `json:"width"`
			Height   float64     `json:"height"`
			Rotate   int         `json:"rotate"`
			NormText string      `json:"normText"`
			Glyphs   [][]float64 `json:"glyphs"`
		} `json:"pages"`
	}
	if err := json.Unmarshal(raw, &doc); err != nil || len(doc.Pages) == 0 {
		return nil, errors.New("invalid darwin coords")
	}
	pages := make([]pdfPageCoordIndex, 0, len(doc.Pages))
	totalGlyphs := 0
	for _, dp := range doc.Pages {
		glyphs := make([]pdfGlyphBox, 0, len(dp.Glyphs))
		for _, g := range dp.Glyphs {
			if len(g) < 4 {
				continue
			}
			glyphs = append(glyphs, pdfGlyphBox{
				X:        g[0],
				Y:        g[1],
				W:        g[2],
				FontSize: g[3],
			})
		}
		totalGlyphs += len(glyphs)
		w := dp.Width
		h := dp.Height
		if w <= 0 {
			w = 612
		}
		if h <= 0 {
			h = 792
		}
		pages = append(pages, pdfPageCoordIndex{
			Page:     dp.Page,
			LLX:      dp.LLX,
			LLY:      dp.LLY,
			Width:    w,
			Height:   h,
			Rotate:   dp.Rotate,
			NormText: dp.NormText,
			Glyphs:   glyphs,
		})
	}
	if totalGlyphs == 0 {
		return nil, errors.New("no glyphs extracted")
	}
	return &pdfDocCoordIndex{Pages: pages}, nil
}

func loadPDFCoordIndexViaPdftotext(abs string) (*pdfDocCoordIndex, error) {
	if abs == "" {
		return nil, errors.New("empty path")
	}
	bin, err := exec.LookPath("pdftotext")
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, bin, "-cropbox", "-bbox", abs, "-")
	var out bytes.Buffer
	cmd.Stdout = &out
	if err := cmd.Run(); err != nil {
		return nil, err
	}
	type xmlWord struct {
		XMin float64 `xml:"xMin,attr"`
		YMin float64 `xml:"yMin,attr"`
		XMax float64 `xml:"xMax,attr"`
		YMax float64 `xml:"yMax,attr"`
		Text string  `xml:",chardata"`
	}
	type xmlPage struct {
		Width  float64   `xml:"width,attr"`
		Height float64   `xml:"height,attr"`
		Words  []xmlWord `xml:"word"`
	}
	type xmlDoc struct {
		Pages []xmlPage `xml:"body>doc>page"`
	}
	var parsed xmlDoc
	if err := xml.Unmarshal(out.Bytes(), &parsed); err != nil || len(parsed.Pages) == 0 {
		return nil, errors.New("invalid bbox xml")
	}
	pages := make([]pdfPageCoordIndex, 0, len(parsed.Pages))
	totalGlyphs := 0
	for i, xp := range parsed.Pages {
		dispW, dispH := xp.Width, xp.Height
		if dispW <= 0 {
			dispW = 612
		}
		if dispH <= 0 {
			dispH = 792
		}
		maxWX, maxWY := 0.0, 0.0
		for _, wd := range xp.Words {
			if wd.XMax > maxWX {
				maxWX = wd.XMax
			}
			if wd.YMax > maxWY {
				maxWY = wd.YMax
			}
		}
		// 部分 Poppler 版本在页面 Rotate=90/270 时未交换 <page width/height>，此处按最大词框自动校正
		if (maxWX > dispW+2 || maxWY > dispH+2) && maxWX <= dispH+8 && maxWY <= dispW+8 {
			dispW, dispH = dispH, dispW
		}
		var norm strings.Builder
		var glyphs []pdfGlyphBox
		for _, wd := range xp.Words {
			cleaned := stripSpaceLower(wd.Text)
			if cleaned == "" {
				continue
			}
			runes := []rune(cleaned)
			ww := math.Max(1, wd.XMax-wd.XMin)
			wh := math.Max(1, wd.YMax-wd.YMin)
			wPer := ww / float64(len(runes))
			baseY := dispH - wd.YMax + 0.25*wh
			fs := wh * 0.75
			for k, r := range runes {
				norm.WriteRune(r)
				glyphs = append(glyphs, pdfGlyphBox{
					X:        wd.XMin + float64(k)*wPer,
					Y:        baseY,
					W:        wPer,
					FontSize: fs,
				})
			}
		}
		totalGlyphs += len(glyphs)
		pages = append(pages, pdfPageCoordIndex{
			Page:     i + 1,
			LLX:      0,
			LLY:      0,
			Width:    dispW,
			Height:   dispH,
			Rotate:   0,
			NormText: norm.String(),
			Glyphs:   glyphs,
		})
	}
	if totalGlyphs == 0 {
		return nil, errors.New("no bbox words")
	}
	return &pdfDocCoordIndex{Pages: pages}, nil
}

func loadPDFCoordIndex(f *os.File, size int64, cacheKey string) (*pdfDocCoordIndex, error) {
	if cacheKey != "" {
		pdfCoordCache.mu.Lock()
		cached := pdfCoordCache.items[cacheKey]
		pdfCoordCache.mu.Unlock()
		if cached != nil {
			return cached, nil
		}
	}

	var idx *pdfDocCoordIndex
	abs := f.Name()
	if abs != "" {
		if raw, err := pdfCoordsDarwin(abs); err == nil {
			if parsed, err2 := parsePDFCoordsDarwin(raw); err2 == nil {
				idx = parsed
			}
		}
		if idx == nil {
			if parsed, err := loadPDFCoordIndexViaPdftotext(abs); err == nil {
				idx = parsed
			}
		}
	}
	if idx == nil {
		r, err := pdf.NewReader(f, size)
		if err != nil {
			return nil, err
		}
		total := r.NumPage()
		pages := make([]pdfPageCoordIndex, 0, total)
		for i := 1; i <= total; i++ {
			pages = append(pages, buildPDFPageIndex(i, r.Page(i)))
		}
		idx = &pdfDocCoordIndex{Pages: pages}
	}

	if cacheKey != "" {
		pdfCoordCache.mu.Lock()
		if _, exists := pdfCoordCache.items[cacheKey]; !exists {
			if len(pdfCoordCache.order) >= 16 {
				evict := pdfCoordCache.order[0]
				pdfCoordCache.order = pdfCoordCache.order[1:]
				delete(pdfCoordCache.items, evict)
			}
			pdfCoordCache.order = append(pdfCoordCache.order, cacheKey)
			pdfCoordCache.items[cacheKey] = idx
		}
		pdfCoordCache.mu.Unlock()
	}
	return idx, nil
}

func scorePageContext(pageNorm string, startByte, endByte int, ctxBefore, ctxAfter string) int {
	ctx := stripSpaceLower(ctxBefore + " " + ctxAfter)
	if len(ctx) < 6 {
		return 0
	}
	ctxRunes := []rune(ctx)
	lo := startByte - 360
	if lo < 0 {
		lo = 0
	}
	hi := endByte + 360
	if hi > len(pageNorm) {
		hi = len(pageNorm)
	}
	window := pageNorm[lo:hi]
	score := 0
	for i := 0; i+6 <= len(ctxRunes) && i < 180; i += 6 {
		sub := string(ctxRunes[i : i+6])
		if strings.Contains(window, sub) {
			score++
		}
	}
	return score
}

func overlapsClaimedRange(claimed [][2]int, start, end int) bool {
	for _, r := range claimed {
		if start < r[1] && end > r[0] {
			return true
		}
	}
	return false
}

func locatePDFAnnotation(idx *pdfDocCoordIndex, item store.DocumentAnnotation, claimed map[int][][2]int) []store.AnnotationPosition {
	if idx == nil || len(idx.Pages) == 0 {
		return nil
	}
	needle := stripSpaceLower(item.AnchorText)
	if utf8.RuneCountInString(needle) < 2 {
		return nil
	}
	needleRunes := utf8.RuneCountInString(needle)
	type scoredHit struct {
		Pos       store.AnnotationPosition
		Score     int
		StartRune int
		EndRune   int
	}
	var hits []scoredHit
	for _, p := range idx.Pages {
		if p.NormText == "" || len(p.Glyphs) == 0 {
			continue
		}
		searchFrom := 0
		for searchFrom < len(p.NormText) {
			rel := strings.Index(p.NormText[searchFrom:], needle)
			if rel < 0 {
				break
			}
			pos := searchFrom + rel
			startRune := utf8.RuneCountInString(p.NormText[:pos])
			endRune := startRune + needleRunes
			if endRune-1 >= len(p.Glyphs) {
				break
			}
			searchFrom = pos + len(needle)
			if claimed != nil && overlapsClaimedRange(claimed[p.Page], startRune, endRune) {
				continue
			}
			nx, ny := pdfToNormalized(p.Glyphs[endRune-1], p)
			sc := scorePageContext(p.NormText, pos, pos+len(needle), item.ContextBefore, item.ContextAfter)
			hits = append(hits, scoredHit{
				Pos:       store.AnnotationPosition{Page: p.Page, NX: nx, NY: ny},
				Score:     sc,
				StartRune: startRune,
				EndRune:   endRune,
			})
			break
		}
	}
	if len(hits) == 0 {
		return nil
	}
	sort.SliceStable(hits, func(i, j int) bool {
		if hits[i].Score != hits[j].Score {
			return hits[i].Score > hits[j].Score
		}
		return hits[i].Pos.Page < hits[j].Pos.Page
	})
	best := hits[0]
	if claimed != nil {
		claimed[best.Pos.Page] = append(claimed[best.Pos.Page], [2]int{best.StartRune, best.EndRune})
	}
	return []store.AnnotationPosition{best.Pos}
}

func (s *Server) enrichPDFAnnotations(ws store.Workspace, p, hash string, items []store.DocumentAnnotation) []store.DocumentAnnotation {
	if len(items) == 0 || !strings.EqualFold(path.Ext(p), ".pdf") {
		return items
	}
	f, info, err := openDocumentSource(ws, p)
	if err != nil {
		return items
	}
	defer f.Close()
	cacheKey := ws.ID + "\x00" + ws.RootPath + "\x00" + p + "\x00" + hash + "\x00" + strconv.FormatInt(info.ModTime().UnixNano(), 10)
	idx, err := loadPDFCoordIndex(f, info.Size(), cacheKey)
	if err != nil || idx == nil {
		return items
	}
	out := make([]store.DocumentAnnotation, len(items))
	copy(out, items)
	// 先匹配较长词条并记录已占用字符区间，避免子串词条在同一词旁边重复落点
	order := make([]int, len(out))
	for i := range order {
		order[i] = i
	}
	sort.SliceStable(order, func(i, j int) bool {
		return utf8.RuneCountInString(out[order[i]].AnchorText) > utf8.RuneCountInString(out[order[j]].AnchorText)
	})
	claimed := map[int][][2]int{}
	for _, idxItem := range order {
		out[idxItem].Positions = locatePDFAnnotation(idx, out[idxItem], claimed)
	}
	return out
}

func (s *Server) enrichPDFAnnotation(ws store.Workspace, p string, item store.DocumentAnnotation) store.DocumentAnnotation {
	list := s.enrichPDFAnnotations(ws, p, item.ContentHash, []store.DocumentAnnotation{item})
	if len(list) == 1 {
		return list[0]
	}
	return item
}
