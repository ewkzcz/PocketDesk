/** 本机已连接电脑的资料与配对凭证。 */
package store

import (
	"context"
	"database/sql"
	"errors"
)

/** ComputerPeer：本机连接的另一台电脑。 */
type ComputerPeer struct {
	Fingerprint string `json:"id"`
	Name        string `json:"name"`
	Address     string `json:"address"`
	Token       string `json:"-"`
}

/** SaveComputer：保存或更新电脑连接。 */
func (s *Store) SaveComputer(ctx context.Context, peer ComputerPeer) error {
	_, err := s.db.ExecContext(ctx, `INSERT INTO computers(fingerprint,name,address,token) VALUES(?,?,?,?)
		ON CONFLICT(fingerprint) DO UPDATE SET name=excluded.name,address=excluded.address,token=excluded.token`,
		peer.Fingerprint, peer.Name, peer.Address, peer.Token)
	return err
}

/** Computers：列出已连接的电脑。 */
func (s *Store) Computers(ctx context.Context) ([]ComputerPeer, error) {
	rows, err := s.db.QueryContext(ctx, "SELECT fingerprint,name,address FROM computers ORDER BY name,fingerprint")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	peers := []ComputerPeer{}
	for rows.Next() {
		var peer ComputerPeer
		if err := rows.Scan(&peer.Fingerprint, &peer.Name, &peer.Address); err != nil {
			return nil, err
		}
		peers = append(peers, peer)
	}
	return peers, rows.Err()
}

/** ComputerPeer：按证书指纹读取连接资料。 */
func (s *Store) ComputerPeer(ctx context.Context, id string) (ComputerPeer, error) {
	peer := ComputerPeer{Fingerprint: id}
	err := s.db.QueryRowContext(ctx, "SELECT name,address,token FROM computers WHERE fingerprint=?", id).
		Scan(&peer.Name, &peer.Address, &peer.Token)
	if errors.Is(err, sql.ErrNoRows) {
		return peer, ErrNotFound
	}
	return peer, err
}

/** ForgetComputer：移除本机保存的连接。 */
func (s *Store) ForgetComputer(ctx context.Context, id string) error {
	_, err := s.db.ExecContext(ctx, "DELETE FROM computers WHERE fingerprint=?", id)
	return err
}
