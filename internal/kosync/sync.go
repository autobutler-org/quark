package kosync

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"maps"
	"math"
	"net/http"
	"slices"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

type putProgressRequest struct {
	Document   string   `json:"document"`
	Progress   string   `json:"progress"`
	Percentage *float64 `json:"percentage"`
	Device     string   `json:"device"`
	DeviceID   string   `json:"device_id"`
}

type putProgressResponse struct {
	Document  string `json:"document"`
	Timestamp int64  `json:"timestamp"`
}

type getProgressResponse struct {
	Document   string  `json:"document"`
	Progress   string  `json:"progress"`
	Percentage float64 `json:"percentage"`
	Device     string  `json:"device"`
	DeviceID   string  `json:"device_id"`
	Timestamp  int64   `json:"timestamp"`
}

func (h *handler) mountedSerials() []string {
	if h.deps.VFSRegistry == nil {
		return []string{""}
	}
	namespaces := vfs.FilesNamespaces(h.deps.VFSRegistry)
	if len(namespaces) == 0 {
		return []string{""}
	}
	return slices.Sorted(maps.Keys(namespaces))
}

// resolveBookForUser matches a kosync document hash against book_library on
// mounted drives using the lookup priority in docs/design/koreader-sync.md:
//  1. Exact partial-MD5 match (koreader_hash) filtered by accessutil.Access.
//     Multiple readable identical copies prefer the copy with the most
//     recently updated reading_state for this user, else lowest book_library.id.
//  2. Filename-MD5 fallback (filename_md5) filtered by accessutil.Access.
//     If more than one distinct readable book matches, refuses to guess and
//     treats the document as unmatched.
func (h *handler) resolveBookForUser(ctx context.Context, caller authenticatedCaller, doc string) (db.BookLibrary, bool, error) {
	serialsJSON := db.MarshalStringList(h.mountedSerials())

	byHash, err := h.deps.Database.Queries.ListBooksByKOReaderHash(ctx, db.ListBooksByKOReaderHashParams{
		KoreaderHash: doc,
		Serials:      serialsJSON,
	})
	if err != nil {
		return db.BookLibrary{}, false, err
	}
	var readable []db.BookLibrary
	for _, row := range byHash {
		if caller.Access.Check(row.DeviceSerial, row.RelPath, accessutil.Read).Readable {
			readable = append(readable, row)
		}
	}
	if len(readable) == 1 {
		return readable[0], true, nil
	}
	if len(readable) > 1 {
		chosen, err := h.pickDuplicateCopy(ctx, caller.UserID, readable)
		if err != nil {
			return db.BookLibrary{}, false, err
		}
		return chosen, true, nil
	}

	// Fallback: filename MD5 matching (opt-in setting in KOReader).
	byName, err := h.deps.Database.Queries.ListBooksByFilenameMD5(ctx, db.ListBooksByFilenameMD5Params{
		FilenameMd5: doc,
		Serials:     serialsJSON,
	})
	if err != nil {
		return db.BookLibrary{}, false, err
	}
	readable = readable[:0]
	for _, row := range byName {
		if caller.Access.Check(row.DeviceSerial, row.RelPath, accessutil.Read).Readable {
			readable = append(readable, row)
		}
	}
	// Ambiguity guard: only accept an unambiguous single match on filename_md5.
	if len(readable) == 1 {
		return readable[0], true, nil
	}
	return db.BookLibrary{}, false, nil
}

func (h *handler) pickDuplicateCopy(ctx context.Context, userID int64, copies []db.BookLibrary) (db.BookLibrary, error) {
	best := copies[0]
	var bestState *db.ReadingState
	for _, candidate := range copies {
		st, err := h.deps.Database.Queries.GetReadingState(ctx, db.GetReadingStateParams{
			UserID:       userID,
			DeviceSerial: candidate.DeviceSerial,
			RelPath:      candidate.RelPath,
		})
		if errors.Is(err, sql.ErrNoRows) {
			continue
		}
		if err != nil {
			return db.BookLibrary{}, err
		}
		if bestState == nil || st.UpdatedAt.After(bestState.UpdatedAt) {
			s := st
			bestState = &s
			best = candidate
		}
	}
	return best, nil
}

func validatePutRequest(req putProgressRequest) bool {
	if !isValidDocument(req.Document) {
		return false
	}
	if req.Percentage == nil {
		return false
	}
	pct := *req.Percentage
	if math.IsNaN(pct) || math.IsInf(pct, 0) || pct < 0 || pct > 1 {
		return false
	}
	if len(req.Progress) > maxProgressBytes || len(req.Device) > maxDeviceBytes || len(req.DeviceID) > maxDeviceIDBytes {
		return false
	}
	return true
}

func (h *handler) handlePutProgress(c *gin.Context, caller authenticatedCaller) {
	body, err := io.ReadAll(io.LimitReader(c.Request.Body, maxBodyBytes+1))
	if err != nil || len(body) > maxBodyBytes {
		writeJSONError(c, http.StatusForbidden, "Invalid request")
		return
	}
	var req putProgressRequest
	if err := json.Unmarshal(body, &req); err != nil || !validatePutRequest(req) {
		writeJSONError(c, http.StatusForbidden, "Invalid request")
		return
	}

	ctx := c.Request.Context()
	book, matched, err := h.resolveBookForUser(ctx, caller, req.Document)
	if err != nil {
		writeJSONError(c, http.StatusInternalServerError, "Internal server error")
		return
	}

	now := h.now()
	if !matched {
		var saved db.KoreaderUnmatchedProgress
		err := db.InTx(ctx, h.deps.Database.Db, func(q db.Querier) error {
			var txErr error
			saved, txErr = q.UpsertKOReaderUnmatchedProgress(ctx, db.UpsertKOReaderUnmatchedProgressParams{
				UserID:     caller.UserID,
				Document:   req.Document,
				Progress:   req.Progress,
				Percentage: round4(*req.Percentage),
				Device:     req.Device,
				DeviceID:   req.DeviceID,
				Now:        now,
			})
			if txErr != nil {
				return txErr
			}
			return q.PruneKOReaderUnmatchedProgress(ctx, db.PruneKOReaderUnmatchedProgressParams{
				UserID:    caller.UserID,
				KeepLimit: maxUnmatchedPerUser,
			})
		})
		if err != nil {
			writeJSONError(c, http.StatusInternalServerError, "Internal server error")
			return
		}
		c.JSON(http.StatusOK, putProgressResponse{
			Document:  req.Document,
			Timestamp: saved.UpdatedAt.Unix(),
		})
		return
	}

	format := books.Format(book.Format)
	var responseTS int64
	err = db.InTx(ctx, h.deps.Database.Db, func(q db.Querier) error {
		existing, stateErr := q.GetReadingState(ctx, db.GetReadingStateParams{
			UserID:       caller.UserID,
			DeviceSerial: book.DeviceSerial,
			RelPath:      book.RelPath,
		})
		hasExisting := true
		if errors.Is(stateErr, sql.ErrNoRows) {
			hasExisting = false
		} else if stateErr != nil {
			return stateErr
		}

		var syncStatePtr *db.KoreaderSyncState
		if ss, ssErr := q.GetKOReaderSyncState(ctx, db.GetKOReaderSyncStateParams{
			UserID:       caller.UserID,
			DeviceSerial: book.DeviceSerial,
			RelPath:      book.RelPath,
		}); ssErr == nil {
			syncStatePtr = &ss
		} else if !errors.Is(ssErr, sql.ErrNoRows) {
			return ssErr
		}

		xpointer := ""
		if format != books.FormatPDF && !format.IsComic() {
			xpointer = req.Progress
		}

		if hasExisting && shouldGuardCloseEcho(format, existing, syncStatePtr, req.Progress, *req.Percentage) {
			// Preserve Quark's exact BookLocator and updated_at while keeping
			// the incoming XPointer for any second KOReader device.
			if _, txErr := q.UpsertKOReaderSyncState(ctx, db.UpsertKOReaderSyncStateParams{
				UserID:       caller.UserID,
				DeviceSerial: book.DeviceSerial,
				RelPath:      book.RelPath,
				Xpointer:     xpointer,
				RawDevice:    req.Device,
				DeviceID:     req.DeviceID,
				Now:          now,
			}); txErr != nil {
				return txErr
			}
			if txErr := q.DeleteKOReaderUnmatchedProgress(ctx, db.DeleteKOReaderUnmatchedProgressParams{
				UserID:   caller.UserID,
				Document: req.Document,
			}); txErr != nil {
				return txErr
			}
			responseTS = existing.UpdatedAt.Unix()
			return nil
		}

		locator, quarkProgress := toQuarkPlace(format, int(book.PageCount), req.Progress, *req.Percentage)
		saved, txErr := q.SaveReadingPlace(ctx, db.SaveReadingPlaceParams{
			UserID:       caller.UserID,
			DeviceSerial: book.DeviceSerial,
			RelPath:      book.RelPath,
			Locator:      locator,
			Progress:     quarkProgress,
			Finished:     quarkProgress == 1,
			DeviceName:   friendlyDeviceName(caller.Label, req.Device),
			Now:          now,
		})
		if txErr != nil {
			return txErr
		}
		if _, txErr := q.UpsertKOReaderSyncState(ctx, db.UpsertKOReaderSyncStateParams{
			UserID:       caller.UserID,
			DeviceSerial: book.DeviceSerial,
			RelPath:      book.RelPath,
			Xpointer:     xpointer,
			RawDevice:    req.Device,
			DeviceID:     req.DeviceID,
			Now:          now,
		}); txErr != nil {
			return txErr
		}
		if txErr := q.DeleteKOReaderUnmatchedProgress(ctx, db.DeleteKOReaderUnmatchedProgressParams{
			UserID:   caller.UserID,
			Document: req.Document,
		}); txErr != nil {
			return txErr
		}
		responseTS = saved.UpdatedAt.Unix()
		return nil
	})
	if err != nil {
		writeJSONError(c, http.StatusInternalServerError, "Internal server error")
		return
	}

	c.JSON(http.StatusOK, putProgressResponse{
		Document:  req.Document,
		Timestamp: responseTS,
	})
}

func (h *handler) handleGetProgress(c *gin.Context, caller authenticatedCaller, doc string) {
	if !isValidDocument(doc) {
		writeJSONError(c, http.StatusForbidden, "Invalid request")
		return
	}

	ctx := c.Request.Context()
	book, matched, err := h.resolveBookForUser(ctx, caller, doc)
	if err != nil {
		writeJSONError(c, http.StatusInternalServerError, "Internal server error")
		return
	}

	if matched {
		state, stateErr := h.deps.Database.Queries.GetReadingState(ctx, db.GetReadingStateParams{
			UserID:       caller.UserID,
			DeviceSerial: book.DeviceSerial,
			RelPath:      book.RelPath,
		})
		if stateErr != nil && !errors.Is(stateErr, sql.ErrNoRows) {
			writeJSONError(c, http.StatusInternalServerError, "Internal server error")
			return
		}
		if stateErr == nil {
			var syncStatePtr *db.KoreaderSyncState
			if ss, ssErr := h.deps.Database.Queries.GetKOReaderSyncState(ctx, db.GetKOReaderSyncStateParams{
				UserID:       caller.UserID,
				DeviceSerial: book.DeviceSerial,
				RelPath:      book.RelPath,
			}); ssErr == nil {
				syncStatePtr = &ss
			} else if !errors.Is(ssErr, sql.ErrNoRows) {
				writeJSONError(c, http.StatusInternalServerError, "Internal server error")
				return
			}
			progress, percentage, device, deviceID := toKOReaderProgress(books.Format(book.Format), int(book.PageCount), state, syncStatePtr)
			c.JSON(http.StatusOK, getProgressResponse{
				Document:   doc,
				Progress:   progress,
				Percentage: percentage,
				Device:     device,
				DeviceID:   deviceID,
				Timestamp:  state.UpdatedAt.Unix(),
			})
			return
		}

		// Matched book has no reading_state yet: check if progress was
		// previously pushed while the book was sideloaded, and promote it into
		// reading_state so Quark picks it up too.
		unmatched, uErr := h.deps.Database.Queries.GetKOReaderUnmatchedProgress(ctx, db.GetKOReaderUnmatchedProgressParams{
			UserID:   caller.UserID,
			Document: doc,
		})
		if errors.Is(uErr, sql.ErrNoRows) {
			c.JSON(http.StatusOK, gin.H{})
			return
		}
		if uErr != nil {
			writeJSONError(c, http.StatusInternalServerError, "Internal server error")
			return
		}
		format := books.Format(book.Format)
		if err := h.promoteUnmatched(ctx, caller, book, format, unmatched); err != nil {
			writeJSONError(c, http.StatusInternalServerError, "Internal server error")
			return
		}
		c.JSON(http.StatusOK, getProgressResponse{
			Document:   doc,
			Progress:   unmatched.Progress,
			Percentage: round4(unmatched.Percentage),
			Device:     unmatched.Device,
			DeviceID:   unmatched.DeviceID,
			Timestamp:  unmatched.UpdatedAt.Unix(),
		})
		return
	}

	// Unmatched (sideloaded) document: serve from the user's own capped fallback table.
	unmatched, err := h.deps.Database.Queries.GetKOReaderUnmatchedProgress(ctx, db.GetKOReaderUnmatchedProgressParams{
		UserID:   caller.UserID,
		Document: doc,
	})
	if errors.Is(err, sql.ErrNoRows) {
		c.JSON(http.StatusOK, gin.H{})
		return
	}
	if err != nil {
		writeJSONError(c, http.StatusInternalServerError, "Internal server error")
		return
	}
	c.JSON(http.StatusOK, getProgressResponse{
		Document:   doc,
		Progress:   unmatched.Progress,
		Percentage: round4(unmatched.Percentage),
		Device:     unmatched.Device,
		DeviceID:   unmatched.DeviceID,
		Timestamp:  unmatched.UpdatedAt.Unix(),
	})
}

func (h *handler) promoteUnmatched(ctx context.Context, caller authenticatedCaller, book db.BookLibrary, format books.Format, unmatched db.KoreaderUnmatchedProgress) error {
	locator, quarkProgress := toQuarkPlace(format, int(book.PageCount), unmatched.Progress, unmatched.Percentage)
	xpointer := ""
	if format != books.FormatPDF && !format.IsComic() {
		xpointer = unmatched.Progress
	}
	return db.InTx(ctx, h.deps.Database.Db, func(q db.Querier) error {
		if _, err := q.SaveReadingPlace(ctx, db.SaveReadingPlaceParams{
			UserID:       caller.UserID,
			DeviceSerial: book.DeviceSerial,
			RelPath:      book.RelPath,
			Locator:      locator,
			Progress:     quarkProgress,
			Finished:     quarkProgress == 1,
			DeviceName:   friendlyDeviceName(caller.Label, unmatched.Device),
			Now:          unmatched.UpdatedAt,
		}); err != nil {
			return err
		}
		if _, err := q.UpsertKOReaderSyncState(ctx, db.UpsertKOReaderSyncStateParams{
			UserID:       caller.UserID,
			DeviceSerial: book.DeviceSerial,
			RelPath:      book.RelPath,
			Xpointer:     xpointer,
			RawDevice:    unmatched.Device,
			DeviceID:     unmatched.DeviceID,
			Now:          unmatched.UpdatedAt,
		}); err != nil {
			return err
		}
		return q.DeleteKOReaderUnmatchedProgress(ctx, db.DeleteKOReaderUnmatchedProgressParams{
			UserID:   caller.UserID,
			Document: unmatched.Document,
		})
	})
}
