/**
 * 文件传输助手的中转记录：其他电脑发来的文件，等本机确认后再下载。
 */
package store

import (
	"context"
	"database/sql"
	"errors"
)

/** 中转文件状态 */
const (
	RelayPending = "pending"
	RelayDone    = "done"
	RelayIgnored = "ignored"
)

/** AssistantRelay：一条其他电脑发来的文件记录 */
type AssistantRelay struct {
	ID        string `json:"id"`
	Source    string `json:"source"`
	SourceSeq int64  `json:"sourceSeq"`
	// Kind：outbox 表示源电脑待发队列里的文件，assistant 表示源电脑收件目录里的文件
	Kind   string `json:"kind"`
	Ref    string `json:"ref"`
	Name   string `json:"name"`
	Size   int64  `json:"size"`
	SHA256 string `json:"sha256"`
	Mime   string `json:"mime"`
	Status string `json:"status"`
	// Path：接收后本机上的完整路径
	Path      string `json:"path"`
	CreatedAt int64  `json:"createdAt"`
}

const relayCols = `id,source,source_seq,kind,ref,name,size,sha256,mime,status,path,created_at`

/** CreateRelay：登记一条中转记录；同一来源同一事件只记一次，返回是否新建 */
func (s *Store) CreateRelay(ctx context.Context, r AssistantRelay) (AssistantRelay, bool, error) {
	if r.Status == "" {
		r.Status = RelayPending
	}
	if r.CreatedAt == 0 {
		r.CreatedAt = s.nowMs()
	}
	res, err := s.db.ExecContext(ctx,
		`INSERT INTO assistant_relays(`+relayCols+`) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)
		 ON CONFLICT(source,source_seq) DO NOTHING`,
		r.ID, r.Source, r.SourceSeq, r.Kind, r.Ref, r.Name, r.Size, r.SHA256, r.Mime, r.Status, r.Path, r.CreatedAt)
	if err != nil {
		return AssistantRelay{}, false, err
	}
	n, _ := res.RowsAffected()
	if n > 0 {
		return r, true, nil
	}
	old, err := s.RelayBySource(ctx, r.Source, r.SourceSeq)
	return old, false, err
}

/** Relay：按编号读取 */
func (s *Store) Relay(ctx context.Context, id string) (AssistantRelay, error) {
	return scanRelay(s.db.QueryRowContext(ctx, `SELECT `+relayCols+` FROM assistant_relays WHERE id=?`, id))
}

/** RelayBySource：按来源电脑与事件序号读取 */
func (s *Store) RelayBySource(ctx context.Context, source string, seq int64) (AssistantRelay, error) {
	return scanRelay(s.db.QueryRowContext(ctx, `SELECT `+relayCols+` FROM assistant_relays WHERE source=? AND source_seq=?`, source, seq))
}

/** PendingRelays：还没接收或忽略的记录 */
func (s *Store) PendingRelays(ctx context.Context) ([]AssistantRelay, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT `+relayCols+` FROM assistant_relays WHERE status=? ORDER BY created_at`, RelayPending)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []AssistantRelay{}
	for rows.Next() {
		r, err := scanRelay(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

/** SetRelayStatus：更新接收状态与本机路径 */
func (s *Store) SetRelayStatus(ctx context.Context, id, status, path string) error {
	res, err := s.db.ExecContext(ctx, `UPDATE assistant_relays SET status=?,path=? WHERE id=?`, status, path, id)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	return nil
}

/** scanRelay：读取一行中转记录 */
func scanRelay(r scanner) (AssistantRelay, error) {
	var x AssistantRelay
	err := r.Scan(&x.ID, &x.Source, &x.SourceSeq, &x.Kind, &x.Ref, &x.Name, &x.Size, &x.SHA256, &x.Mime, &x.Status, &x.Path, &x.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return x, ErrNotFound
	}
	return x, err
}
