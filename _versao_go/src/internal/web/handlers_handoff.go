package web

import (
	"errors"
	"mime"
	"mime/multipart"
	"net/http"
	"os"
	"slices"

	"orchestrator/internal/handoff"
)

const maxHandoffListed = 50

// handoffDirs valida o bot e devolve (criando) as pastas dele.
func (s *Server) handoffDirs(w http.ResponseWriter, r *http.Request) (handoff.Dirs, bool) {
	id := r.PathValue("bot")
	if _, ok := s.Catalog.Lookup(id); !ok {
		writeError(w, http.StatusNotFound, "Bot não encontrado.")
		return handoff.Dirs{}, false
	}
	dirs, err := handoff.For(s.config().HandoffDir, id)
	if err != nil {
		s.logf("pastas de troca do bot %s: %v", id, err)
		writeError(w, http.StatusInternalServerError, "Não foi possível acessar as pastas de troca.")
		return handoff.Dirs{}, false
	}
	return dirs, true
}

func (s *Server) handoffList(w http.ResponseWriter, r *http.Request) {
	dirs, ok := s.handoffDirs(w, r)
	if !ok {
		return
	}
	writeJSON(w, http.StatusOK, handoff.Summarize(dirs, maxHandoffListed))
}

// uploadFilePart acha o campo "file". O nome vem do cabeçalho bruto: o Go já
// aplicaria filepath.Base em Part.FileName(), escondendo tentativas como "../x".
func uploadFilePart(mr *multipart.Reader) (*multipart.Part, string, error) {
	for {
		p, err := mr.NextPart()
		if err != nil {
			return nil, "", err
		}
		if p.FormName() != "file" {
			p.Close()
			continue
		}
		_, params, err := mime.ParseMediaType(p.Header.Get("Content-Disposition"))
		if err != nil {
			return nil, "", err
		}
		return p, params["filename"], nil
	}
}

func (s *Server) handoffUpload(w http.ResponseWriter, r *http.Request) {
	dirs, ok := s.handoffDirs(w, r)
	if !ok {
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, maxUploadBody+(1<<20))
	mr, err := r.MultipartReader()
	if err != nil {
		writeError(w, http.StatusBadRequest, "Envie o arquivo em multipart/form-data, no campo file.")
		return
	}
	part, name, err := uploadFilePart(mr)
	if err != nil {
		writeError(w, http.StatusBadRequest, "Campo file ausente ou inválido.")
		return
	}
	defer part.Close()
	if !handoff.SafeName(name) {
		writeError(w, http.StatusBadRequest, "Nome de arquivo não permitido.")
		return
	}
	n, err := handoff.WriteAtomic(dirs.Inbox, name, part, maxUploadBody)
	if err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) || errors.Is(err, handoff.ErrTooLarge) {
			writeError(w, http.StatusRequestEntityTooLarge, "Arquivo maior que 20 MB.")
			return
		}
		if errors.Is(err, handoff.ErrExists) {
			writeError(w, http.StatusConflict, "Já existe um arquivo com esse nome.")
			return
		}
		s.logf("upload para %s: %v", r.PathValue("bot"), err)
		writeError(w, http.StatusInternalServerError, "Não foi possível gravar o arquivo.")
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"name": name, "size": n})
}

type moveRequest struct {
	From string `json:"from"`
	To   string `json:"to"`
	Name string `json:"name"`
}

func (s *Server) handoffMove(w http.ResponseWriter, r *http.Request) {
	dirs, ok := s.handoffDirs(w, r)
	if !ok {
		return
	}
	var in moveRequest
	if !decodeJSON(w, r, &in) {
		return
	}
	if !slices.Contains(handoff.Folders, in.From) || !slices.Contains(handoff.Folders, in.To) || !handoff.SafeName(in.Name) {
		writeError(w, http.StatusBadRequest, "Pasta ou arquivo inválido.")
		return
	}
	if err := handoff.Move(dirs, in.From, in.To, in.Name); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			writeError(w, http.StatusNotFound, "Arquivo não encontrado.")
			return
		}
		if errors.Is(err, handoff.ErrExists) {
			writeError(w, http.StatusConflict, "Já existe um arquivo com esse nome no destino.")
			return
		}
		s.logf("movendo arquivo: %v", err)
		writeError(w, http.StatusInternalServerError, "Não foi possível mover o arquivo.")
		return
	}
	writeOK(w)
}
