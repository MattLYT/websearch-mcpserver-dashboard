package dashboard

import (
	"bytes"
	"crypto/rand"
	"encoding/json"
	"io/fs"
	"net/http"
	"strings"

	"websearch/pkg/i18n"
)

const previewPath = "/dashboard/next/"
const previewBootstrapAnchor = `<script id="websearch-bootstrap"></script>`

func (h *Handler) registerPreview(mux *http.ServeMux, guard func(http.HandlerFunc) http.HandlerFunc, assets fs.FS) {
	dist, _ := fs.Sub(assets, "dist")
	static := http.StripPrefix(previewPath, http.FileServerFS(dist))
	mux.HandleFunc(strings.TrimSuffix(previewPath, "/"), guard(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, previewPath, http.StatusTemporaryRedirect)
	}))
	mux.HandleFunc(previewPath, guard(i18n.HTTP(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			w.Header().Set("Allow", "GET, HEAD")
			methodNotAllowed(w)
			return
		}
		w.Header().Set("Cache-Control", "no-cache")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		switch r.URL.Path {
		case previewPath:
			h.servePreviewIndex(w, r, dist)
		case previewPath + "index.html":
			http.Redirect(w, r, "./", http.StatusTemporaryRedirect)
		default:
			name := strings.TrimPrefix(r.URL.Path, previewPath)
			info, err := fs.Stat(dist, name)
			if err != nil || !info.Mode().IsRegular() {
				http.NotFound(w, r)
				return
			}
			static.ServeHTTP(w, r)
		}
	})))
}

func (h *Handler) servePreviewIndex(w http.ResponseWriter, r *http.Request, dist fs.FS) {
	page, err := fs.ReadFile(dist, "index.html")
	if err != nil || !bytes.Contains(page, []byte(previewBootstrapAnchor)) {
		http.Error(w, "index.html unavailable", http.StatusInternalServerError)
		return
	}
	code := i18n.FromContext(r.Context()).Code()
	catalogs := map[string]json.RawMessage{
		i18n.Zh: i18n.RawMessages(i18n.Zh, "web"),
		i18n.En: i18n.RawMessages(i18n.En, "web"),
	}
	brand := brandView(h.conf)
	// Custom local logos arrive from the existing guarded endpoint. Keep this
	// page offline even when the legacy dashboard uses an external brand logo.
	if brand["logo"] != "/__admin/api/brand/logo" {
		brand["logo"] = ""
	}
	payload, err := json.Marshal(map[string]any{"catalogs": catalogs, "brand": brand, "locale": code})
	if err != nil {
		http.Error(w, "index.html unavailable", http.StatusInternalServerError)
		return
	}
	nonce := rand.Text()
	bootstrap := `<script nonce="` + nonce + `">(() => { const boot = ` + string(payload) + `;
` + previewBootstrap + `
})();</script>`
	page = bytes.Replace(page, []byte(previewBootstrapAnchor), []byte(bootstrap), 1)
	w.Header().Set("Content-Security-Policy", "default-src 'self'; script-src 'self' 'nonce-"+nonce+"'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'")
	w.Header().Add("Vary", "Accept-Language")
	if r.Method == http.MethodHead {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		return
	}
	writeDashboardIndex(w, page, code)
}

// Apply persisted preferences before the stylesheet or module can paint. The
// API and the app still start with the negotiated language when set to auto.
const previewBootstrap = `
window.__DEFAULT_LOCALE__ = boot.locale;
window.__I18N_CATALOGS__ = boot.catalogs;
window.__BRAND__ = boot.brand;
let theme, density, language, brand;
try {
  theme = localStorage.getItem('websearch.theme');
  density = localStorage.getItem('websearch.density');
  language = localStorage.getItem('websearch.language');
  brand = localStorage.getItem('websearch.brand');
} catch {}
const html = document.documentElement;
const locale = language === 'en' || language === 'zh' ? language : boot.locale;
window.__I18N__ = boot.catalogs[locale];
html.lang = locale === 'en' ? 'en' : 'zh-CN';
html.dataset.theme = theme === 'dark' || theme === 'light' ? theme
  : (matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light');
html.dataset.density = density === 'compact' ? 'compact' : 'normal';
const brandOverride = brand === 'green' || brand === 'blue' || brand === 'mono';
html.dataset.brand = brandOverride ? brand : boot.brand.theme;
if (!brandOverride && boot.brand.accent) html.style.setProperty('--brand-accent', boot.brand.accent);
`
