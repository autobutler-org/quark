package opensubsonic

// cspell:ignore restapi subsonic Subsonic OpenSubsonic openSubsonic serverVersion jsonp JSONP coverArt albumList2 searchResult3 bitRate playCount tokenInfo

import (
	"encoding/json"
	"encoding/xml"
	"errors"
	"net/http"
	"net/url"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/gin-gonic/gin"
)

const (
	subsonicXMLNS   = "http://subsonic.org/restapi"
	protocolVersion = "1.16.1"
	serverType      = "quark"

	ignoredArticles = "The El La Los Las Le Les"
)

// Standard Subsonic / OpenSubsonic error codes.
const (
	errCodeGeneric          = 0
	errCodeMissingParam     = 10
	errCodeWrongAuth        = 40
	errCodeAuthNotSupported = 42
	errCodeConflictingAuth  = 43
	errCodeInvalidAPIKey    = 44
	errCodeNotAuthorized    = 50
	errCodeNotFound         = 70
)

type responseFormat int

const (
	formatXML responseFormat = iota
	formatJSON
)

type jsonEnvelope struct {
	Response response `json:"subsonic-response"`
}

type response struct {
	XMLName       xml.Name `xml:"subsonic-response" json:"-"`
	XMLNS         string   `xml:"xmlns,attr" json:"-"`
	Status        string   `xml:"status,attr" json:"status"`
	Version       string   `xml:"version,attr" json:"version"`
	Type          string   `xml:"type,attr" json:"type"`
	ServerVersion string   `xml:"serverVersion,attr" json:"serverVersion"`
	OpenSubsonic  bool     `xml:"openSubsonic,attr" json:"openSubsonic"`

	Error         *subsonicError `xml:"error,omitempty" json:"error,omitempty"`
	License       *licenseBody   `xml:"license,omitempty" json:"license,omitempty"`
	Extensions    []extension    `xml:"openSubsonicExtensions,omitempty" json:"openSubsonicExtensions,omitempty"`
	TokenInfo     *tokenInfoBody `xml:"tokenInfo,omitempty" json:"tokenInfo,omitempty"`
	MusicFolders  *musicFolders  `xml:"musicFolders,omitempty" json:"musicFolders,omitempty"`
	Indexes       *indexesBody   `xml:"indexes,omitempty" json:"indexes,omitempty"`
	Directory     *directoryBody `xml:"directory,omitempty" json:"directory,omitempty"`
	Genres        *genresBody    `xml:"genres,omitempty" json:"genres,omitempty"`
	Artists       *artistsID3    `xml:"artists,omitempty" json:"artists,omitempty"`
	Artist        *artistID3     `xml:"artist,omitempty" json:"artist,omitempty"`
	AlbumList2    *albumList2    `xml:"albumList2,omitempty" json:"albumList2,omitempty"`
	Album         *albumID3      `xml:"album,omitempty" json:"album,omitempty"`
	Song          *child         `xml:"song,omitempty" json:"song,omitempty"`
	SearchResult3 *searchResult3 `xml:"searchResult3,omitempty" json:"searchResult3,omitempty"`
	Playlists     *playlistsBody `xml:"playlists,omitempty" json:"playlists,omitempty"`
	Playlist      *playlistBody  `xml:"playlist,omitempty" json:"playlist,omitempty"`
	Starred2      *starred2Body  `xml:"starred2,omitempty" json:"starred2,omitempty"`
}

type subsonicError struct {
	Code    int    `xml:"code,attr" json:"code"`
	Message string `xml:"message,attr" json:"message"`
}

type licenseBody struct {
	Valid bool `xml:"valid,attr" json:"valid"`
}

type extension struct {
	Name     string `xml:"name,attr" json:"name"`
	Versions []int  `xml:"versions" json:"versions"`
}

type tokenInfoBody struct {
	Username string `xml:"username,attr" json:"username"`
}

type musicFolders struct {
	MusicFolder []musicFolder `xml:"musicFolder" json:"musicFolder"`
}

type musicFolder struct {
	ID   int    `xml:"id,attr" json:"id"`
	Name string `xml:"name,attr" json:"name"`
}

type indexesBody struct {
	LastModified    int64         `xml:"lastModified,attr" json:"lastModified"`
	IgnoredArticles string        `xml:"ignoredArticles,attr" json:"ignoredArticles"`
	Index           []folderIndex `xml:"index,omitempty" json:"index,omitempty"`
	Child           []child       `xml:"child,omitempty" json:"child,omitempty"`
}

type folderIndex struct {
	Name   string        `xml:"name,attr" json:"name"`
	Artist []folderEntry `xml:"artist" json:"artist"`
}

type folderEntry struct {
	ID   string `xml:"id,attr" json:"id"`
	Name string `xml:"name,attr" json:"name"`
}

type directoryBody struct {
	ID     string  `xml:"id,attr" json:"id"`
	Parent string  `xml:"parent,attr,omitempty" json:"parent,omitempty"`
	Name   string  `xml:"name,attr" json:"name"`
	Child  []child `xml:"child,omitempty" json:"child,omitempty"`
}

type genresBody struct {
	Genre []genreEntry `xml:"genre" json:"genre"`
}

type genreEntry struct {
	SongCount  int    `xml:"songCount,attr" json:"songCount"`
	AlbumCount int    `xml:"albumCount,attr" json:"albumCount"`
	Value      string `xml:",chardata" json:"value"`
}

type artistsID3 struct {
	IgnoredArticles string          `xml:"ignoredArticles,attr" json:"ignoredArticles"`
	Index           []artistIndexID `xml:"index" json:"index"`
}

type artistIndexID struct {
	Name   string      `xml:"name,attr" json:"name"`
	Artist []artistID3 `xml:"artist" json:"artist"`
}

type artistID3 struct {
	ID         string     `xml:"id,attr" json:"id"`
	Name       string     `xml:"name,attr" json:"name"`
	CoverArt   string     `xml:"coverArt,attr,omitempty" json:"coverArt,omitempty"`
	AlbumCount int        `xml:"albumCount,attr" json:"albumCount"`
	Starred    string     `xml:"starred,attr,omitempty" json:"starred,omitempty"`
	UserRating int        `xml:"userRating,attr,omitempty" json:"userRating,omitempty"`
	Album      []albumID3 `xml:"album,omitempty" json:"album,omitempty"`
}

type albumList2 struct {
	Album []albumID3 `xml:"album" json:"album"`
}

type albumID3 struct {
	ID         string  `xml:"id,attr" json:"id"`
	Name       string  `xml:"name,attr" json:"name"`
	Artist     string  `xml:"artist,attr,omitempty" json:"artist,omitempty"`
	ArtistID   string  `xml:"artistId,attr,omitempty" json:"artistId,omitempty"`
	CoverArt   string  `xml:"coverArt,attr,omitempty" json:"coverArt,omitempty"`
	SongCount  int     `xml:"songCount,attr" json:"songCount"`
	Duration   int64   `xml:"duration,attr" json:"duration"`
	Created    string  `xml:"created,attr,omitempty" json:"created,omitempty"`
	Year       int     `xml:"year,attr,omitempty" json:"year,omitempty"`
	Genre      string  `xml:"genre,attr,omitempty" json:"genre,omitempty"`
	Starred    string  `xml:"starred,attr,omitempty" json:"starred,omitempty"`
	UserRating int     `xml:"userRating,attr,omitempty" json:"userRating,omitempty"`
	Song       []child `xml:"song,omitempty" json:"song,omitempty"`
}

type child struct {
	ID          string `xml:"id,attr" json:"id"`
	Parent      string `xml:"parent,attr,omitempty" json:"parent,omitempty"`
	IsDir       bool   `xml:"isDir,attr" json:"isDir"`
	Title       string `xml:"title,attr" json:"title"`
	Album       string `xml:"album,attr,omitempty" json:"album,omitempty"`
	Artist      string `xml:"artist,attr,omitempty" json:"artist,omitempty"`
	Track       int    `xml:"track,attr,omitempty" json:"track,omitempty"`
	DiscNumber  int    `xml:"discNumber,attr,omitempty" json:"discNumber,omitempty"`
	Year        int    `xml:"year,attr,omitempty" json:"year,omitempty"`
	Genre       string `xml:"genre,attr,omitempty" json:"genre,omitempty"`
	CoverArt    string `xml:"coverArt,attr,omitempty" json:"coverArt,omitempty"`
	Size        int64  `xml:"size,attr,omitempty" json:"size,omitempty"`
	ContentType string `xml:"contentType,attr,omitempty" json:"contentType,omitempty"`
	Suffix      string `xml:"suffix,attr,omitempty" json:"suffix,omitempty"`
	Duration    int64  `xml:"duration,attr,omitempty" json:"duration,omitempty"`
	BitRate     int    `xml:"bitRate,attr,omitempty" json:"bitRate,omitempty"`
	Path        string `xml:"path,attr,omitempty" json:"path,omitempty"`
	Created     string `xml:"created,attr,omitempty" json:"created,omitempty"`
	AlbumID     string `xml:"albumId,attr,omitempty" json:"albumId,omitempty"`
	ArtistID    string `xml:"artistId,attr,omitempty" json:"artistId,omitempty"`
	Type        string `xml:"type,attr,omitempty" json:"type,omitempty"`
	MediaType   string `xml:"mediaType,attr,omitempty" json:"mediaType,omitempty"`
	PlayCount   int64  `xml:"playCount,attr,omitempty" json:"playCount,omitempty"`
	Played      string `xml:"played,attr,omitempty" json:"played,omitempty"`
	Starred     string `xml:"starred,attr,omitempty" json:"starred,omitempty"`
	UserRating  int    `xml:"userRating,attr,omitempty" json:"userRating,omitempty"`
}

type starred2Body struct {
	Artist []artistID3 `xml:"artist,omitempty" json:"artist,omitempty"`
	Album  []albumID3  `xml:"album,omitempty" json:"album,omitempty"`
	Song   []child     `xml:"song,omitempty" json:"song,omitempty"`
}

type searchResult3 struct {
	Artist []artistID3 `xml:"artist,omitempty" json:"artist,omitempty"`
	Album  []albumID3  `xml:"album,omitempty" json:"album,omitempty"`
	Song   []child     `xml:"song,omitempty" json:"song,omitempty"`
}

type playlistsBody struct {
	Playlist []playlistBody `xml:"playlist" json:"playlist"`
}

type playlistBody struct {
	ID        string  `xml:"id,attr" json:"id"`
	Name      string  `xml:"name,attr" json:"name"`
	Owner     string  `xml:"owner,attr" json:"owner"`
	Public    bool    `xml:"public,attr" json:"public"`
	SongCount int     `xml:"songCount,attr" json:"songCount"`
	Duration  int64   `xml:"duration,attr" json:"duration"`
	Created   string  `xml:"created,attr,omitempty" json:"created,omitempty"`
	Changed   string  `xml:"changed,attr,omitempty" json:"changed,omitempty"`
	CoverArt  string  `xml:"coverArt,attr,omitempty" json:"coverArt,omitempty"`
	Entry     []child `xml:"entry,omitempty" json:"entry,omitempty"`
}

const (
	ctxKeyParams = "opensubsonicParams"
	ctxKeyFormat = "opensubsonicFormat"
)

var errFormTooLarge = errors.New("request body too large")

// parseRequestParams merges URL query parameters with POST formPost
// (application/x-www-form-urlencoded) parameters, capping POST bodies at
// maxFormBodyBytes.
func parseRequestParams(c *gin.Context) (url.Values, error) {
	vals := url.Values{}
	for k, vs := range c.Request.URL.Query() {
		vals[k] = append([]string(nil), vs...)
	}
	if c.Request.Method == http.MethodPost {
		ct := c.GetHeader("Content-Type")
		if ct == "" || strings.HasPrefix(strings.ToLower(ct), "application/x-www-form-urlencoded") {
			c.Request.Body = http.MaxBytesReader(c.Writer, c.Request.Body, maxFormBodyBytes)
			if err := c.Request.ParseForm(); err != nil {
				var maxErr *http.MaxBytesError
				if errors.As(err, &maxErr) {
					return nil, errFormTooLarge
				}
				return nil, err
			}
			for k, vs := range c.Request.PostForm {
				vals[k] = append(vals[k], vs...)
			}
		}
	}
	return vals, nil
}

func requestParams(c *gin.Context) url.Values {
	if vals, ok := ctxutil.Get[url.Values](c, ctxKeyParams); ok && vals != nil {
		return vals
	}
	return c.Request.URL.Query()
}

func paramString(c *gin.Context, key string) string {
	return requestParams(c).Get(key)
}

func paramValues(c *gin.Context, key string) []string {
	return requestParams(c)[key]
}

func requestFormat(c *gin.Context) responseFormat {
	if f, ok := ctxutil.Get[responseFormat](c, ctxKeyFormat); ok {
		return f
	}
	if strings.EqualFold(paramString(c, "f"), "json") {
		return formatJSON
	}
	return formatXML
}

func (h *handler) baseResponse(status string) response {
	return response{
		XMLNS:         subsonicXMLNS,
		Status:        status,
		Version:       protocolVersion,
		Type:          serverType,
		ServerVersion: h.deps.ServerVersion,
		OpenSubsonic:  true,
	}
}

func (h *handler) writeOK(c *gin.Context, fill func(*response)) {
	resp := h.baseResponse("ok")
	if fill != nil {
		fill(&resp)
	}
	h.writeEnvelope(c, resp)
}

func (h *handler) writeError(c *gin.Context, code int, message string) {
	resp := h.baseResponse("failed")
	resp.Error = &subsonicError{Code: code, Message: message}
	h.writeEnvelope(c, resp)
}

func (h *handler) writeEnvelope(c *gin.Context, resp response) {
	c.Header("Cache-Control", "private, no-store")
	c.Header("X-Content-Type-Options", "nosniff")
	if requestFormat(c) == formatJSON {
		data, err := json.Marshal(jsonEnvelope{Response: resp})
		if err != nil {
			c.AbortWithStatus(http.StatusInternalServerError)
			return
		}
		c.Data(http.StatusOK, "application/json; charset=utf-8", data)
		return
	}
	body, err := xml.Marshal(resp)
	if err != nil {
		c.AbortWithStatus(http.StatusInternalServerError)
		return
	}
	out := make([]byte, 0, len(xml.Header)+len(body))
	out = append(out, xml.Header...)
	out = append(out, body...)
	c.Data(http.StatusOK, "application/xml; charset=utf-8", out)
}
