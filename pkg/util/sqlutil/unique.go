package sqlutil

import "errors"

// postgresUniqueViolation is the SQLSTATE PostgreSQL gives a unique violation.
const postgresUniqueViolation = "23505"

// sqlStateError is an error that carries an SQLSTATE, as pgconn.PgError does.
type sqlStateError interface {
	error
	SQLState() string
}

// IsUniqueConstraintErr reports whether err is a PostgreSQL unique-constraint
// violation (SQLSTATE 23505), inspected through the SQLState() method pgconn's
// PgError implements so this package imports no driver.
//
// The statement that failed has also aborted its transaction: a caller inside
// db.InTx must return rather than execute further statements.
func IsUniqueConstraintErr(err error) bool {
	if err == nil {
		return false
	}
	if stateErr, ok := errors.AsType[sqlStateError](err); ok {
		return stateErr.SQLState() == postgresUniqueViolation
	}
	return false
}
