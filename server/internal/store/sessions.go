/**
 * 会话表与事件表的读写，事件序号在事务内递增保证连续。
 */
package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"strings"
	"sync"
)

/** Session：一个聊天窗口或终端会话 */
type Session struct {
	ID             string `json:"id"`
	Kind           string `json:"kind"`
	Title          string `json:"title"`
	WorkspaceID    string `json:"workspaceId"`
	Cwd            string `json:"cwd"`
	Model          string `json:"model"`
	AgentSessionID string `json:"agentSessionId"`
	State          string `json:"state"`
	Pinned         bool   `json:"pinned"`
	LastSeq        int64  `json:"lastSeq"`
	Preview        string `json:"preview"`
	CreatedAt      int64  `json:"createdAt"`
	UpdatedAt      int64  `json:"updatedAt"`
	// AutoApprove：免审批会话（快捷启动 ccs、cx 等），所有操作自动放行
	AutoApprove bool `json:"autoApprove"`
	// Muted：关闭提醒，待审批与完成时不再推送通知
	Muted bool `json:"muted"`
	// Provider：本会话使用的模型供应商（CC Switch 中的供应商 ID），空为跟随电脑当前设置
	Provider string `json:"provider"`
	// LogOffset：电脑上原会话记录已同步到的位置，用于接着电脑上的会话聊时补上电脑端新增的对话
	LogOffset int64 `json:"-"`
	// Instruction：通讯录模板的系统提示词，每轮发送时放在用户输入前面
	Instruction string `json:"instruction"`
	// Preset：通讯录模板的标识与参数（JSON 文本），界面据此显示与修改
	Preset string `json:"preset"`
	// Hidden：已在电脑或手机上删除的会话；只在软件里隐藏，电脑上的 Agent 会话记录保留
	Hidden bool `json:"hidden,omitempty"`
}

/** Event：会话内按序号递增的事件 */
type Event struct {
	Session   string          `json:"session"`
	Seq       int64           `json:"seq"`
	Type      string          `json:"type"`
	Data      json.RawMessage `json:"data"`
	CreatedAt int64           `json:"createdAt"`
}

const sessionCols = `id,kind,title,workspace_id,cwd,model,agent_session_id,state,pinned,last_seq,preview,created_at,updated_at,auto_approve,muted,provider,log_offset,instruction,preset,hidden`

/** CreateSession：新建会话 */
func (s *Store) CreateSession(ctx context.Context, x Session) (Session, error) {
	now := s.nowMs()
	x.CreatedAt, x.UpdatedAt = now, now
	x.Hidden = false
	_, err := s.db.ExecContext(ctx,
		`INSERT INTO sessions(`+sessionCols+`) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)`,
		x.ID, x.Kind, x.Title, x.WorkspaceID, x.Cwd, x.Model, x.AgentSessionID, x.State,
		boolInt(x.Pinned), x.LastSeq, x.Preview, x.CreatedAt, x.UpdatedAt, boolInt(x.AutoApprove), boolInt(x.Muted), x.Provider, x.LogOffset, x.Instruction, x.Preset, boolInt(x.Hidden))
	return x, err
}

/** Session：按 ID 查询 */
func (s *Store) Session(ctx context.Context, id string) (Session, error) {
	return scanSession(s.db.QueryRowContext(ctx, `SELECT `+sessionCols+` FROM sessions WHERE id=?`, id))
}

/** Sessions：全部可见会话，置顶优先，再按更新时间倒序 */
func (s *Store) Sessions(ctx context.Context) ([]Session, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT `+sessionCols+` FROM sessions WHERE hidden=0 ORDER BY pinned DESC, updated_at DESC`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Session{}
	for rows.Next() {
		x, err := scanSession(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, x)
	}
	return out, rows.Err()
}

/** SessionPatch：可单独更新的字段，nil 表示不改 */
type SessionPatch struct {
	Title          *string
	Cwd            *string
	Model          *string
	AgentSessionID *string
	State          *string
	Pinned         *bool
	Preview        *string
	Muted          *bool
	Provider       *string
	LogOffset      *int64
	Instruction    *string
	Preset         *string
}

/**
 * UpdateSession：按补丁更新会话
 *
 * 处理流程：
 * 1、读出当前值
 * 2、合并补丁字段
 * 3、整行写回并刷新更新时间
 */
func (s *Store) UpdateSession(ctx context.Context, id string, p SessionPatch) (Session, error) {
	var out Session
	err := s.tx(ctx, func(t *sql.Tx) error {
		// 1、当前值
		cur, err := scanSession(t.QueryRowContext(ctx, `SELECT `+sessionCols+` FROM sessions WHERE id=?`, id))
		if err != nil {
			return err
		}
		// 2、合并
		if p.Title != nil {
			cur.Title = *p.Title
		}
		if p.Cwd != nil {
			cur.Cwd = *p.Cwd
		}
		if p.Model != nil {
			cur.Model = *p.Model
		}
		if p.AgentSessionID != nil {
			cur.AgentSessionID = *p.AgentSessionID
		}
		if p.State != nil {
			cur.State = *p.State
		}
		if p.Pinned != nil {
			cur.Pinned = *p.Pinned
		}
		if p.Preview != nil {
			cur.Preview = *p.Preview
		}
		if p.Muted != nil {
			cur.Muted = *p.Muted
		}
		if p.Provider != nil {
			cur.Provider = *p.Provider
		}
		if p.LogOffset != nil {
			cur.LogOffset = *p.LogOffset
		}
		if p.Instruction != nil {
			cur.Instruction = *p.Instruction
		}
		if p.Preset != nil {
			cur.Preset = *p.Preset
		}
		cur.UpdatedAt = s.nowMs()
		// 3、写回
		_, err = t.ExecContext(ctx,
			`UPDATE sessions SET title=?,cwd=?,model=?,agent_session_id=?,state=?,pinned=?,preview=?,muted=?,provider=?,log_offset=?,instruction=?,preset=?,updated_at=? WHERE id=?`,
			cur.Title, cur.Cwd, cur.Model, cur.AgentSessionID, cur.State, boolInt(cur.Pinned), cur.Preview, boolInt(cur.Muted), cur.Provider, cur.LogOffset, cur.Instruction, cur.Preset, cur.UpdatedAt, id)
		out = cur
		return err
	})
	return out, err
}

/** HideSession：在软件里删除会话（电脑和手机都隐藏），不动电脑上的 Agent 会话记录 */
func (s *Store) HideSession(ctx context.Context, id string) error {
	res, err := s.db.ExecContext(ctx, `UPDATE sessions SET hidden=1 WHERE id=?`, id)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	return nil
}

/** UnhideSession：重新显示之前删除的会话 */
func (s *Store) UnhideSession(ctx context.Context, id string) (Session, error) {
	res, err := s.db.ExecContext(ctx, `UPDATE sessions SET hidden=0 WHERE id=?`, id)
	if err != nil {
		return Session{}, err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return Session{}, ErrNotFound
	}
	return s.Session(ctx, id)
}

/** DeleteSession：删除会话及其事件、审批、规则 */
func (s *Store) DeleteSession(ctx context.Context, id string) error {
	return s.tx(ctx, func(t *sql.Tx) error {
		res, err := t.ExecContext(ctx, `DELETE FROM sessions WHERE id=?`, id)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return ErrNotFound
		}
		for _, q := range []string{`DELETE FROM events WHERE session_id=?`, `DELETE FROM approvals WHERE session_id=?`, `DELETE FROM rules WHERE session_id=?`, `DELETE FROM turn_diffs WHERE session_id=?`} {
			if _, err := t.ExecContext(ctx, q, id); err != nil {
				return err
			}
		}
		return nil
	})
}

/** DeleteSessionEvents：按序号列表删除会话中的指定消息事件 */
func (s *Store) DeleteSessionEvents(ctx context.Context, sessionID string, seqs []int64) error {
	if len(seqs) == 0 {
		return nil
	}
	marks := strings.Repeat("?,", len(seqs))
	marks = marks[:len(marks)-1]
	args := make([]any, 0, 1+len(seqs))
	args = append(args, sessionID)
	for _, seq := range seqs {
		args = append(args, seq)
	}
	_, err := s.db.ExecContext(ctx, `DELETE FROM events WHERE session_id=? AND seq IN (`+marks+`)`, args...)
	return err
}

/**
 * AppendEvent：追加事件并分配下一个序号
 *
 * 处理流程：
 * 1、在事务内把会话的 last_seq 加一
 * 2、用新序号写入事件
 * 3、返回带序号的事件
 */
func (s *Store) AppendEvent(ctx context.Context, sessionID, typ string, data any) (Event, error) {
	raw, err := json.Marshal(data)
	if err != nil {
		return Event{}, err
	}
	ev := Event{Session: sessionID, Type: typ, Data: raw, CreatedAt: s.nowMs()}
	err = s.tx(ctx, func(t *sql.Tx) error {
		// 1、递增序号
		if err := t.QueryRowContext(ctx,
			`UPDATE sessions SET last_seq=last_seq+1, updated_at=? WHERE id=? RETURNING last_seq`, ev.CreatedAt, sessionID).
			Scan(&ev.Seq); err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return ErrNotFound
			}
			return err
		}
		// 2、写入事件
		_, err := t.ExecContext(ctx, `INSERT INTO events(session_id,seq,type,data,created_at) VALUES(?,?,?,?,?)`,
			sessionID, ev.Seq, typ, string(raw), ev.CreatedAt)
		return err
	})
	return ev, err
}

/**
 * AppendEventThen：写入事件后在同一把会话锁内执行 then（用于推送）
 * 同一会话的并发写入会按序号依次推送，手机不会先收到大序号而把小序号当成重复丢弃
 */
func (s *Store) AppendEventThen(ctx context.Context, sessionID, typ string, data any, then func(Event)) (Event, error) {
	v, _ := s.emitLocks.LoadOrStore(sessionID, &sync.Mutex{})
	mu := v.(*sync.Mutex)
	mu.Lock()
	defer mu.Unlock()
	e, err := s.AppendEvent(ctx, sessionID, typ, data)
	if err == nil && then != nil {
		then(e)
	}
	return e, err
}

func (s *Store) ClearHistory(ctx context.Context, id string, publish func(Event)) (Event, error) {
	v, _ := s.emitLocks.LoadOrStore(id, &sync.Mutex{})
	mu := v.(*sync.Mutex)
	mu.Lock()
	defer mu.Unlock()
	e := Event{Session: id, Type: "history.cleared", Data: json.RawMessage("{}"), CreatedAt: s.nowMs()}
	err := s.tx(ctx, func(t *sql.Tx) error {
		err := t.QueryRowContext(ctx, `UPDATE sessions SET last_seq=last_seq+1, preview='', updated_at=?
			WHERE id=? RETURNING last_seq`, e.CreatedAt, id).Scan(&e.Seq)
		if err != nil {
			return err
		}
		if _, err = t.ExecContext(ctx, `DELETE FROM events WHERE session_id=?`, id); err != nil {
			return err
		}
		_, err = t.ExecContext(ctx, `INSERT INTO events(session_id,seq,type,data,created_at) VALUES(?,?,?,?,?)`,
			id, e.Seq, e.Type, string(e.Data), e.CreatedAt)
		return err
	})
	if err == nil {
		publish(e)
	}
	return e, err
}

/** EventsAfter：取某序号之后的事件，最多 limit 条 */
func (s *Store) EventsAfter(ctx context.Context, sessionID string, after int64, limit int) ([]Event, error) {
	if limit <= 0 || limit > 5000 {
		limit = 5000
	}
	rows, err := s.db.QueryContext(ctx,
		`SELECT session_id,seq,type,data,created_at FROM events WHERE session_id=? AND seq>? ORDER BY seq LIMIT ?`,
		sessionID, after, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Event{}
	for rows.Next() {
		var e Event
		var data string
		if err := rows.Scan(&e.Session, &e.Seq, &e.Type, &data, &e.CreatedAt); err != nil {
			return nil, err
		}
		e.Data = json.RawMessage(data)
		out = append(out, e)
	}
	return out, rows.Err()
}

/**
 * ChatTurnsBefore：取最近 limit 条用户消息与回答完成事件（升序返回）
 *
 * 只查 msg.user 和 msg.done，避免流式增量把最近的问答挤出查询范围。
 */
func (s *Store) ChatTurnsBefore(ctx context.Context, sessionID string, limit int) ([]Event, error) {
	if limit <= 0 || limit > 4000 {
		limit = 4000
	}
	rows, err := s.db.QueryContext(ctx,
		`SELECT session_id,seq,type,data,created_at FROM events
		 WHERE session_id=? AND type IN ('msg.user','msg.done')
		 ORDER BY seq DESC LIMIT ?`, sessionID, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Event{}
	for rows.Next() {
		var e Event
		var data string
		if err := rows.Scan(&e.Session, &e.Seq, &e.Type, &data, &e.CreatedAt); err != nil {
			return nil, err
		}
		e.Data = json.RawMessage(data)
		out = append(out, e)
	}
	for i, j := 0, len(out)-1; i < j; i, j = i+1, j-1 {
		out[i], out[j] = out[j], out[i]
	}
	return out, rows.Err()
}

/** EventsBefore：取某序号之前最近的 limit 条事件（升序返回），用于上滑加载 */
func (s *Store) EventsBefore(ctx context.Context, sessionID string, before int64, limit int) ([]Event, error) {
	if limit <= 0 || limit > 2000 {
		limit = 2000
	}
	rows, err := s.db.QueryContext(ctx,
		`SELECT session_id,seq,type,data,created_at FROM events WHERE session_id=? AND seq<? ORDER BY seq DESC LIMIT ?`,
		sessionID, before, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Event{}
	for rows.Next() {
		var e Event
		var data string
		if err := rows.Scan(&e.Session, &e.Seq, &e.Type, &data, &e.CreatedAt); err != nil {
			return nil, err
		}
		e.Data = json.RawMessage(data)
		out = append(out, e)
	}
	for i, j := 0, len(out)-1; i < j; i, j = i+1, j-1 {
		out[i], out[j] = out[j], out[i]
	}
	return out, rows.Err()
}

/** scanSession：读取一行会话记录 */
func scanSession(r scanner) (Session, error) {
	var x Session
	var pinned, auto, muted, hidden int
	err := r.Scan(&x.ID, &x.Kind, &x.Title, &x.WorkspaceID, &x.Cwd, &x.Model, &x.AgentSessionID,
		&x.State, &pinned, &x.LastSeq, &x.Preview, &x.CreatedAt, &x.UpdatedAt, &auto, &muted, &x.Provider, &x.LogOffset, &x.Instruction, &x.Preset, &hidden)
	if errors.Is(err, sql.ErrNoRows) {
		return x, ErrNotFound
	}
	x.Pinned = pinned == 1
	x.AutoApprove = auto == 1
	x.Muted = muted == 1
	x.Hidden = hidden == 1
	return x, err
}

/** SaveDiff：保存本轮某个文件的差异文本，供手机点开查看 */
func (s *Store) SaveDiff(ctx context.Context, sessionID, ref, text string) error {
	_, err := s.db.ExecContext(ctx, `INSERT OR REPLACE INTO turn_diffs(session_id,ref,text,created_at) VALUES(?,?,?,?)`, sessionID, ref, text, s.nowMs())
	return err
}

/** Diff：读取保存的差异文本 */
func (s *Store) Diff(ctx context.Context, sessionID, ref string) (string, error) {
	var text string
	err := s.db.QueryRowContext(ctx, `SELECT text FROM turn_diffs WHERE session_id=? AND ref=?`, sessionID, ref).Scan(&text)
	if errors.Is(err, sql.ErrNoRows) {
		return "", ErrNotFound
	}
	return text, err
}

/** EventsOfType：某会话某类型的全部事件（升序） */
func (s *Store) EventsOfType(ctx context.Context, sessionID, typ string) ([]Event, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT session_id,seq,type,data,created_at FROM events WHERE session_id=? AND type=? ORDER BY seq`, sessionID, typ)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Event{}
	for rows.Next() {
		var e Event
		var data string
		if err := rows.Scan(&e.Session, &e.Seq, &e.Type, &data, &e.CreatedAt); err != nil {
			return nil, err
		}
		e.Data = json.RawMessage(data)
		out = append(out, e)
	}
	return out, rows.Err()
}
