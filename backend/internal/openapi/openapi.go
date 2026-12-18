package openapi

import (
	_ "embed"
	"net/http"
)

//go:embed openapi.yaml
var SpecYAML []byte

const swaggerUIHTML = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>DropDeck API Docs</title>
  <link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/swagger-ui-dist@5/swagger-ui.css" />
  <style>
    body {
      margin: 0;
      background: #fafafa;
    }
    .swagger-fallback {
      max-width: 720px;
      margin: 48px auto;
      padding: 24px;
      font-family: system-ui, -apple-system, sans-serif;
      color: #1f2937;
    }
  </style>
</head>
<body>
  <div id="swagger-ui"></div>
  <noscript>
    <div class="swagger-fallback">
      <h2>DropDeck API Documentation</h2>
      <p>JavaScript is required to render Swagger UI. You can download the raw OpenAPI 3.0.3 specification directly at <a href="/api/openapi.yaml">/api/openapi.yaml</a>.</p>
    </div>
  </noscript>
  <script src="https://cdn.jsdelivr.net/npm/swagger-ui-dist@5/swagger-ui-bundle.js"></script>
  <script>
    window.addEventListener('load', function () {
      if (typeof window.SwaggerUIBundle !== 'function') {
        document.getElementById('swagger-ui').innerHTML =
          '<div class="swagger-fallback"><h2>Swagger UI failed to load</h2><p>CDN assets could not be loaded (offline environment?). You can still download the OpenAPI 3.0.3 spec at <a href="/api/openapi.yaml">/api/openapi.yaml</a>.</p></div>';
        return;
      }
      window.SwaggerUIBundle({
        url: '/api/openapi.yaml',
        dom_id: '#swagger-ui',
        deepLinking: true,
        persistAuthorization: true,
        displayRequestDuration: true,
        docExpansion: 'list'
      });
    });
  </script>
</body>
</html>
`

// HandleSpecYAML serves the embedded OpenAPI 3.0.3 YAML specification.
func HandleSpecYAML(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "application/yaml; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(SpecYAML)
}

// HandleSwaggerUI serves the Swagger UI HTML page backed by /api/openapi.yaml.
func HandleSwaggerUI(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write([]byte(swaggerUIHTML))
}
