/**
 * 电脑之间同步文件传输助手的进度与反向令牌。
 */
package store

import (
	"context"
	"database/sql"
	"errors"
)

/** PeerSync：与一台已连接电脑的同步状态 */
type PeerSync struct {
	Peer string `json:"peer"`
	// Cursor：已经同步到的文件传输助手事件序号
	Cursor int64 `json:"cursor"`
	// Initialized：是否已经对过起点；第一次同步只记当前位置，不补发历史
	Initialized bool `json:"initialized"`
	// ReverseToken：本机发给对方的令牌，对方用它读取本机的同步内容
	ReverseToken string `json:"-"`
}

/** PeerSync：读取同步状态，没有记录时返回空状态 */
func (s *Store) PeerSync(ctx context.Context, peer string) (PeerSync, error) {
	ps := PeerSync{Peer: peer}
	var initialized int
	err := s.db.QueryRowContext(ctx, `SELECT cursor,reverse_token,initialized FROM peer_sync WHERE peer=?`, peer).
		Scan(&ps.Cursor, &ps.ReverseToken, &initialized)
	if errors.Is(err, sql.ErrNoRows) {
		return ps, nil
	}
	ps.Initialized = initialized == 1
	return ps, err
}

/** SetPeerCursor：记录已经同步到的事件序号 */
func (s *Store) SetPeerCursor(ctx context.Context, peer string, cursor int64) error {
	_, err := s.db.ExecContext(ctx,
		`INSERT INTO peer_sync(peer,cursor,reverse_token,initialized) VALUES(?,?, '',1)
		 ON CONFLICT(peer) DO UPDATE SET cursor=excluded.cursor, initialized=1`,
		peer, cursor)
	return err
}

/** SetPeerReverseToken：保存发给对方的反向令牌 */
func (s *Store) SetPeerReverseToken(ctx context.Context, peer, token string) error {
	_, err := s.db.ExecContext(ctx,
		`INSERT INTO peer_sync(peer,cursor,reverse_token,initialized) VALUES(?,0,?,0)
		 ON CONFLICT(peer) DO UPDATE SET reverse_token=excluded.reverse_token`,
		peer, token)
	return err
}
