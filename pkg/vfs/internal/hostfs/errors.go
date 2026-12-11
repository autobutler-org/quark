package hostfs

// statusError is a sentinel error that carries an HTTP status code without
// importing pkg/util/serverutil, keeping pkg/vfs free of HTTP layer coupling.
type statusError struct {
	code int
	msg  string
}

func (e statusError) Error() string   { return e.msg }
func (e statusError) HTTPStatus() int { return e.code }
func (e statusError) GetStatus() int  { return e.code }
