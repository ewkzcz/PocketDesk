package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"strings"
	"unicode/utf8"
)

type DocumentPin struct {
	WorkspaceID string `json:"workspaceId"`
	Path        string `json:"path"`
	Size        int64  `json:"size"`
	IsDir       bool   `json:"isDir"`
	UpdatedAt   int64  `json:"updatedAt"`
}

func (s *Store) DocumentPins(ctx context.Context) ([]DocumentPin, error) {
	rows, err := s.db.QueryContext(ctx, `
		SELECT p.workspace_id, p.path, p.size, p.is_dir, p.updated_at
		FROM document_pins p LEFT JOIN workspaces w ON w.id=p.workspace_id
 WHERE w.id IS NOT NULL OR p.workspace_id=?
		ORDER BY p.updated_at DESC, p.path`, ComputerID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	pins := []DocumentPin{}
	for rows.Next() {
		var p DocumentPin
		if err := rows.Scan(&p.WorkspaceID, &p.Path, &p.Size, &p.IsDir, &p.UpdatedAt); err != nil {
			return nil, err
		}
		pins = append(pins, p)
	}
	return pins, rows.Err()
}

func (s *Store) SetDocumentPin(ctx context.Context, p DocumentPin, pinned bool) error {
	if !pinned {
		_, err := s.db.ExecContext(ctx, `DELETE FROM document_pins WHERE workspace_id=? AND path=?`, p.WorkspaceID, p.Path)
		return err
	}
	_, err := s.db.ExecContext(ctx, `INSERT INTO document_pins(workspace_id,path,size,is_dir,updated_at)
		VALUES(?,?,?,?,?) ON CONFLICT(workspace_id,path) DO UPDATE SET size=excluded.size,is_dir=excluded.is_dir`,
		p.WorkspaceID, p.Path, p.Size, p.IsDir, s.nowMs())
	return err
}

type DocumentTurn struct {
	Question  string `json:"question"`
	Answer    string `json:"answer"`
	Reasoning string `json:"reasoning,omitempty"`
}

type DocumentChat struct {
	ID           string         `json:"id"`
	Title        string         `json:"title"`
	MaxTurns     int            `json:"maxTurns"`
	SystemPrompt string         `json:"systemPrompt,omitempty"`
	Turns        []DocumentTurn `json:"turns"`
	UpdatedAt    int64          `json:"updatedAt"`
}

type DocumentChatSummary struct {
	ID        string `json:"id"`
	Title     string `json:"title"`
	UpdatedAt int64  `json:"updatedAt"`
}

func (s *Store) DocumentChats(ctx context.Context, ws, path string) ([]DocumentChatSummary, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT id,title,updated_at,turns FROM document_chats
		WHERE workspace_id=? AND path=? ORDER BY updated_at DESC, rowid DESC`, ws, path)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	chats := []DocumentChatSummary{}
	for rows.Next() {
		var c DocumentChatSummary
		var raw string
		if err := rows.Scan(&c.ID, &c.Title, &c.UpdatedAt, &raw); err != nil {
			return nil, err
		}
		if strings.TrimSpace(c.Title) == "" {
			var turns []DocumentTurn
			if json.Unmarshal([]byte(raw), &turns) == nil && len(turns) > 0 {
				c.Title = documentChatTitle(turns[0].Question)
			} else {
				c.Title = "新建对话"
			}
		}
		chats = append(chats, c)
	}
	return chats, rows.Err()
}

func (s *Store) DocumentChat(ctx context.Context, ws, path, id string) (DocumentChat, error) {
	var c DocumentChat
	var raw string
	err := s.db.QueryRowContext(ctx, `SELECT id,title,max_turns,system_prompt,turns,updated_at
		FROM document_chats WHERE workspace_id=? AND path=? AND id=?`, ws, path, id).
		Scan(&c.ID, &c.Title, &c.MaxTurns, &c.SystemPrompt, &raw, &c.UpdatedAt)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			err = ErrNotFound
		}
		return c, err
	}
	if err := json.Unmarshal([]byte(raw), &c.Turns); err != nil {
		return c, err
	}
	if strings.TrimSpace(c.Title) == "" {
		c.Title = "新建对话"
		if len(c.Turns) > 0 {
			c.Title = documentChatTitle(c.Turns[0].Question)
			_, _ = s.db.ExecContext(ctx, `UPDATE document_chats SET title=? WHERE id=? AND title=''`, c.Title, c.ID)
		}
	}
	return c, nil
}

type KnowledgeDoc struct {
	ID          string `json:"id"`
	WorkspaceID string `json:"workspaceId"`
	SourcePath  string `json:"sourcePath"`
	Path        string `json:"path"`
	Name        string `json:"name"`
	Title       string `json:"title"`
	CreatedAt   int64  `json:"createdAt"`
	UpdatedAt   int64  `json:"updatedAt"`
}

/** KnowledgeDocs：按原文档和搜索词读取关联知识库记录 */
func (s *Store) KnowledgeDocs(ctx context.Context, ws, source, query string) ([]KnowledgeDoc, error) {
	where := `workspace_id=?`
	args := []any{ws}
	if source != "" {
		where += ` AND source_path=?`
		args = append(args, source)
	}
	query = strings.TrimSpace(strings.ToLower(query))
	if query != "" {
		where += ` AND (instr(lower(source_path), ?) > 0 OR instr(lower(path), ?) > 0 OR instr(lower(name), ?) > 0 OR instr(lower(title), ?) > 0)`
		args = append(args, query, query, query, query)
	}
	rows, err := s.db.QueryContext(ctx, `SELECT id,workspace_id,source_path,path,name,title,created_at,updated_at
		FROM knowledge_docs WHERE `+where+` ORDER BY updated_at DESC, rowid DESC`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []KnowledgeDoc{}
	for rows.Next() {
		var d KnowledgeDoc
		if err := rows.Scan(&d.ID, &d.WorkspaceID, &d.SourcePath, &d.Path, &d.Name, &d.Title, &d.CreatedAt, &d.UpdatedAt); err != nil {
			return nil, err
		}
		out = append(out, d)
	}
	return out, rows.Err()
}

/** SaveKnowledgeDoc：保存原文档与生成知识库的绑定关系 */
func (s *Store) SaveKnowledgeDoc(ctx context.Context, d KnowledgeDoc) (KnowledgeDoc, error) {
	if d.ID == "" || d.WorkspaceID == "" || d.SourcePath == "" || d.Path == "" || d.Name == "" {
		return d, ErrNotFound
	}
	now := s.nowMs()
	_, err := s.db.ExecContext(ctx, `INSERT INTO knowledge_docs(id,workspace_id,source_path,path,name,title,created_at,updated_at)
		VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(workspace_id,path) DO UPDATE SET
		source_path=excluded.source_path,name=excluded.name,title=excluded.title,updated_at=excluded.updated_at`,
		d.ID, d.WorkspaceID, d.SourcePath, d.Path, d.Name, d.Title, now, now)
	if err != nil {
		return d, err
	}
	var out KnowledgeDoc
	err = s.db.QueryRowContext(ctx, `SELECT id,workspace_id,source_path,path,name,title,created_at,updated_at
		FROM knowledge_docs WHERE workspace_id=? AND path=?`, d.WorkspaceID, d.Path).
		Scan(&out.ID, &out.WorkspaceID, &out.SourcePath, &out.Path, &out.Name, &out.Title, &out.CreatedAt, &out.UpdatedAt)
	return out, err
}

func (s *Store) CreateDocumentChat(ctx context.Context, ws, path string, c DocumentChat) (DocumentChat, error) {
	c.UpdatedAt, c.Turns = s.nowMs(), []DocumentTurn{}
	_, err := s.db.ExecContext(ctx, `INSERT INTO document_chats(id,workspace_id,path,title,max_turns,system_prompt,turns,updated_at)
		VALUES(?,?,?,?,?,?,'[]',?)`, c.ID, ws, path, c.Title, c.MaxTurns, c.SystemPrompt, c.UpdatedAt)
	return c, err
}

func (s *Store) ConfigureDocumentChat(ctx context.Context, ws, path, id, title string, maxTurns int, systemPrompt string) error {
	_, err := s.db.ExecContext(ctx, `UPDATE document_chats SET title=?,max_turns=?,system_prompt=?,updated_at=?
		WHERE workspace_id=? AND path=? AND id=?`, title, maxTurns, systemPrompt, s.nowMs(), ws, path, id)
	return err
}

func (s *Store) TouchDocumentChat(ctx context.Context, ws, path, id string) error {
	_, err := s.db.ExecContext(ctx, `UPDATE document_chats SET updated_at=?
		WHERE workspace_id=? AND path=? AND id=?`, s.nowMs(), ws, path, id)
	return err
}

func (s *Store) DeleteDocumentChat(ctx context.Context, ws, path, id string) error {
	_, err := s.db.ExecContext(ctx, `DELETE FROM document_chats WHERE workspace_id=? AND path=? AND id=?`, ws, path, id)
	return err
}

func (s *Store) AppendDocumentTurn(ctx context.Context, ws, path string, c DocumentChat, turn DocumentTurn) (bool, error) {
	raw, err := json.Marshal(append(c.Turns, turn))
	if err != nil {
		return false, err
	}
	title := c.Title
	if len(c.Turns) == 0 && (strings.TrimSpace(title) == "" || title == "文档对话" || title == "新建对话") {
		title = documentChatTitle(turn.Question)
	}
	result, err := s.db.ExecContext(ctx, `UPDATE document_chats SET title=?,turns=?,updated_at=?
		WHERE workspace_id=? AND path=? AND id=? AND json_array_length(turns)=?
		AND json_array_length(turns)<max_turns`, title, string(raw), s.nowMs(), ws, path, c.ID, len(c.Turns))
	if err != nil {
		return false, err
	}
	n, err := result.RowsAffected()
	return n == 1, err
}

func documentChatTitle(question string) string {
	title := strings.Join(strings.Fields(question), " ")
	if end := strings.IndexAny(title, "。！？!?\n"); end >= 0 {
		title = title[:end]
	}
	title = strings.TrimSpace(title)
	for utf8.RuneCountInString(title) > 32 {
		runes := []rune(title)
		title = string(runes[:31]) + "…"
	}
	if title == "" {
		return "文档对话"
	}
	return title
}
