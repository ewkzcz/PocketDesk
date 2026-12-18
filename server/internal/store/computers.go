/** 本机已连接电脑的资料与配对凭证。 */
package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"strings"
)

/** ComputerPeer：本机连接的另一台电脑。 */
type ComputerPeer struct {
	Fingerprint string   `json:"id"`
	Name        string   `json:"name"`
	Address     string   `json:"address"`
	Addresses   []string `json:"addresses,omitempty"`
	Token       string   `json:"-"`
}

func mergeComputerAddresses(primary string, lists ...[]string) []string {
	seen := map[string]struct{}{}
	out := make([]string, 0, 8)
	add := func(raw string) {
		addr := strings.TrimSpace(raw)
		if addr == "" {
			return
		}
		if _, ok := seen[addr]; ok {
			return
		}
		seen[addr] = struct{}{}
		out = append(out, addr)
	}
	add(primary)
	for _, list := range lists {
		for _, a := range list {
			add(a)
		}
	}
	return out
}

func encodeComputerAddresses(primary string, list []string) string {
	merged := mergeComputerAddresses(primary, list)
	b, _ := json.Marshal(merged)
	return string(b)
}

func decodeComputerAddresses(primary, raw string) []string {
	var parsed []string
	if strings.TrimSpace(raw) != "" {
		_ = json.Unmarshal([]byte(raw), &parsed)
	}
	return mergeComputerAddresses(primary, parsed)
}

/** SaveComputer：保存或更新电脑连接（保留并合并已发现的备选地址）。 */
func (s *Store) SaveComputer(ctx context.Context, peer ComputerPeer) error {
	var existingRaw string
	_ = s.db.QueryRowContext(ctx, "SELECT addresses FROM computers WHERE fingerprint=?", peer.Fingerprint).Scan(&existingRaw)
	merged := mergeComputerAddresses(peer.Address, peer.Addresses, decodeComputerAddresses("", existingRaw))
	addrJSON, _ := json.Marshal(merged)
	_, err := s.db.ExecContext(ctx, `INSERT INTO computers(fingerprint,name,address,addresses,token) VALUES(?,?,?,?,?)
		ON CONFLICT(fingerprint) DO UPDATE SET name=excluded.name,address=excluded.address,addresses=excluded.addresses,token=excluded.token`,
		peer.Fingerprint, peer.Name, peer.Address, string(addrJSON), peer.Token)
	return err
}

/** UpdateComputerAddresses：更新已知可用地址与主用地址（不改动令牌）。 */
func (s *Store) UpdateComputerAddresses(ctx context.Context, id, activeAddr string, addrs []string) error {
	var curAddr, curRaw string
	err := s.db.QueryRowContext(ctx, "SELECT address,addresses FROM computers WHERE fingerprint=?", id).Scan(&curAddr, &curRaw)
	if errors.Is(err, sql.ErrNoRows) {
		return ErrNotFound
	}
	if err != nil {
		return err
	}
	if strings.TrimSpace(activeAddr) == "" {
		activeAddr = curAddr
	}
	merged := mergeComputerAddresses(activeAddr, addrs, decodeComputerAddresses(curAddr, curRaw))
	addrJSON, _ := json.Marshal(merged)
	_, err = s.db.ExecContext(ctx, "UPDATE computers SET address=?, addresses=? WHERE fingerprint=?", activeAddr, string(addrJSON), id)
	return err
}

/** Computers：列出已连接的电脑。 */
func (s *Store) Computers(ctx context.Context) ([]ComputerPeer, error) {
	rows, err := s.db.QueryContext(ctx, "SELECT fingerprint,name,address,addresses FROM computers ORDER BY name,fingerprint")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	peers := []ComputerPeer{}
	for rows.Next() {
		var peer ComputerPeer
		var rawAddrs string
		if err := rows.Scan(&peer.Fingerprint, &peer.Name, &peer.Address, &rawAddrs); err != nil {
			return nil, err
		}
		peer.Addresses = decodeComputerAddresses(peer.Address, rawAddrs)
		peers = append(peers, peer)
	}
	return peers, rows.Err()
}

/** ComputerPeer：按证书指纹读取连接资料。 */
func (s *Store) ComputerPeer(ctx context.Context, id string) (ComputerPeer, error) {
	peer := ComputerPeer{Fingerprint: id}
	var rawAddrs string
	err := s.db.QueryRowContext(ctx, "SELECT name,address,addresses,token FROM computers WHERE fingerprint=?", id).
		Scan(&peer.Name, &peer.Address, &rawAddrs, &peer.Token)
	if errors.Is(err, sql.ErrNoRows) {
		return peer, ErrNotFound
	}
	if err == nil {
		peer.Addresses = decodeComputerAddresses(peer.Address, rawAddrs)
	}
	return peer, err
}

/** ForgetComputer：移除本机保存的连接。 */
func (s *Store) ForgetComputer(ctx context.Context, id string) error {
	_, err := s.db.ExecContext(ctx, "DELETE FROM computers WHERE fingerprint=?", id)
	return err
}
