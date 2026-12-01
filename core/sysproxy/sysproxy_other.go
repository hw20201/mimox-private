//go:build !windows

package sysproxy

type unsupportedStore struct{}

func defaultStore() Store { return unsupportedStore{} }

func (unsupportedStore) ReadSnapshot() (Snapshot, error) { return Snapshot{}, ErrUnsupported }

func (unsupportedStore) WriteField(string, FieldState) error { return ErrUnsupported }

func (unsupportedStore) NotifyChanged() {}
