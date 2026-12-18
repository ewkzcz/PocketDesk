/**
 * 已配对设备表的读写。
 */
package store

import (
	"context"
	"database/sql"
	"errors"
)

/** Device：已配对的手机或电脑 */
type Device struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Platform  string `json:"platform"`
	TokenHash string `json:"-"`
	InstallID string `json:"-"`
	CreatedAt int64  `json:"createdAt"`
	LastSeen  int64  `json:"lastSeen"`
	Revoked   bool   `json:"revoked"`
}

/** CreateDevice：登记新设备 */
func (s *Store) CreateDevice(ctx context.Context, d Device) (Device, error) {
	now := s.nowMs()
	d.CreatedAt, d.LastSeen = now, now
	_, err := s.db.ExecContext(ctx,
		`INSERT INTO devices(id,name,platform,token_hash,created_at,last_seen,revoked) VALUES(?,?,?,?,?,?,0)`,
		d.ID, d.Name, d.Platform, d.TokenHash, d.CreatedAt, d.LastSeen)
	return d, err
}

/** UpsertDevice：按 ID 新增或更新设备令牌（电脑之间互相授权时使用） */
func (s *Store) UpsertDevice(ctx context.Context, d Device) error {
	now := s.nowMs()
	_, err := s.db.ExecContext(ctx,
		`INSERT INTO devices(id,name,platform,token_hash,created_at,last_seen,revoked) VALUES(?,?,?,?,?,?,0)
		 ON CONFLICT(id) DO UPDATE SET name=excluded.name, platform=excluded.platform, token_hash=excluded.token_hash, revoked=0`,
		d.ID, d.Name, d.Platform, d.TokenHash, now, now)
	return err
}

/** DeviceByTokenHash：按令牌哈希查未吊销的设备 */
func (s *Store) DeviceByTokenHash(ctx context.Context, hash string) (Device, error) {
	row := s.db.QueryRowContext(ctx,
		`SELECT id,name,platform,token_hash,install_id,created_at,last_seen,revoked FROM devices WHERE token_hash=? AND revoked=0`, hash)
	return scanDevice(row)
}

/** Device：按 ID 查设备 */
func (s *Store) Device(ctx context.Context, id string) (Device, error) {
	row := s.db.QueryRowContext(ctx,
		`SELECT id,name,platform,token_hash,install_id,created_at,last_seen,revoked FROM devices WHERE id=?`, id)
	return scanDevice(row)
}

/** Devices：全部设备，按最近在线倒序 */
func (s *Store) Devices(ctx context.Context) ([]Device, error) {
	rows, err := s.db.QueryContext(ctx,
		`SELECT id,name,platform,token_hash,install_id,created_at,last_seen,revoked FROM devices ORDER BY revoked, last_seen DESC`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Device{}
	for rows.Next() {
		d, err := scanDevice(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, d)
	}
	return out, rows.Err()
}

/** TouchDevice：刷新最后在线时间 */
func (s *Store) TouchDevice(ctx context.Context, id string) error {
	_, err := s.db.ExecContext(ctx, `UPDATE devices SET last_seen=? WHERE id=?`, s.nowMs(), id)
	return err
}

/** DeleteDevice：删除设备记录，令牌随之失效 */
func (s *Store) DeleteDevice(ctx context.Context, id string) error {
	res, err := s.db.ExecContext(ctx, `DELETE FROM devices WHERE id=?`, id)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	return nil
}

/**
 * ReplaceInstall：同一台手机重新配对后，删除它以前留下的设备记录
 *
 * 处理流程：
 * 1、有安装编号时，删除带同一个编号的旧记录
 * 2、还没有安装编号的旧版记录，按同名同系统视为同一台手机一并删除
 * 返回删除的设备 ID。
 */
func (s *Store) ReplaceInstall(ctx context.Context, keepID, installID, name, platform string) ([]string, error) {
	if installID == "" {
		return nil, nil
	}
	// 1、记录编号
	if _, err := s.db.ExecContext(ctx, `UPDATE devices SET install_id=? WHERE id=?`, installID, keepID); err != nil {
		return nil, err
	}
	// 2、找出旧记录
	rows, err := s.db.QueryContext(ctx,
		`SELECT id FROM devices WHERE id<>? AND (install_id=? OR (install_id='' AND name=? AND platform=?))`,
		keepID, installID, name, platform)
	if err != nil {
		return nil, err
	}
	var old []string
	for rows.Next() {
		var id string
		if rows.Scan(&id) == nil {
			old = append(old, id)
		}
	}
	rows.Close()
	for _, id := range old {
		if _, err := s.db.ExecContext(ctx, `DELETE FROM devices WHERE id=?`, id); err != nil {
			return old, err
		}
	}
	return old, nil
}

/** RevokeDevice：吊销设备令牌 */
func (s *Store) RevokeDevice(ctx context.Context, id string) error {
	res, err := s.db.ExecContext(ctx, `UPDATE devices SET revoked=1 WHERE id=?`, id)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrNotFound
	}
	return nil
}

/** scanner：兼容 Row 与 Rows */
type scanner interface{ Scan(dest ...any) error }

/** scanDevice：读取一行设备记录 */
func scanDevice(r scanner) (Device, error) {
	var d Device
	var revoked int
	err := r.Scan(&d.ID, &d.Name, &d.Platform, &d.TokenHash, &d.InstallID, &d.CreatedAt, &d.LastSeen, &revoked)
	if errors.Is(err, sql.ErrNoRows) {
		return d, ErrNotFound
	}
	d.Revoked = revoked == 1
	return d, err
}
