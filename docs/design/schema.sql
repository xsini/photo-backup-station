-- Логическая модель ЛР 3. Подключать к отдельной локальной БД журнала.
PRAGMA foreign_keys = ON; -- Повторять на каждом соединении.
PRAGMA journal_mode = DELETE;
PRAGMA synchronous = EXTRA; -- Повторять при открытии рабочего соединения.

CREATE TABLE IF NOT EXISTS backup_session (
    id TEXT PRIMARY KEY NOT NULL,
    target_uuid TEXT NOT NULL,
    target_rel_dir TEXT NOT NULL CHECK (length(target_rel_dir) > 0),
    status TEXT NOT NULL CHECK (
        status IN ('COPYING','VERIFYING','FINALIZING','SUCCEEDED','FAILED','INTERRUPTED')
    ),
    started_at TEXT NOT NULL,
    finished_at TEXT,
    CHECK ((status IN ('SUCCEEDED','FAILED','INTERRUPTED')) = (finished_at IS NOT NULL)),
    UNIQUE (target_uuid, target_rel_dir)
);

CREATE TABLE IF NOT EXISTS file_entry (
    session_id TEXT NOT NULL REFERENCES backup_session(id),
    relative_path TEXT NOT NULL CHECK (length(relative_path) > 0),
    size_bytes INTEGER NOT NULL CHECK (size_bytes >= 0),
    source_sha256 BLOB,
    state TEXT NOT NULL CHECK (state IN ('PLANNED','COPIED','VERIFIED')),
    CHECK (
        (state = 'PLANNED' AND source_sha256 IS NULL) OR
        (state IN ('COPIED','VERIFIED') AND source_sha256 IS NOT NULL AND
         typeof(source_sha256) = 'blob' AND length(source_sha256) = 32)
    ),
    PRIMARY KEY (session_id, relative_path)
);

CREATE TABLE IF NOT EXISTS verification_run (
    id INTEGER PRIMARY KEY,
    session_id TEXT NOT NULL REFERENCES backup_session(id),
    kind TEXT NOT NULL CHECK (kind IN ('INITIAL','RECHECK')),
    status TEXT NOT NULL CHECK (status IN ('RUNNING','PASSED','FAILED','INTERRUPTED')),
    started_at TEXT NOT NULL,
    finished_at TEXT,
    checked_files INTEGER NOT NULL DEFAULT 0 CHECK (checked_files >= 0),
    CHECK ((status <> 'RUNNING') = (finished_at IS NOT NULL))
);

CREATE UNIQUE INDEX IF NOT EXISTS one_initial_check
    ON verification_run(session_id) WHERE kind = 'INITIAL';

CREATE INDEX IF NOT EXISTS lookup_verification ON verification_run(session_id, id);

CREATE TABLE IF NOT EXISTS journal_event (
    id INTEGER PRIMARY KEY,
    session_id TEXT NOT NULL REFERENCES backup_session(id),
    at TEXT NOT NULL,
    level TEXT NOT NULL CHECK (level IN ('INFO','WARNING','ERROR')),
    code TEXT NOT NULL,
    relative_path TEXT,
    message TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS lookup_event ON journal_event(session_id, id);

-- Единый механизм запуска в приложении исключает параллельные операции.
-- Пути ограничиваются корнем сеанса в приложении.
-- Перед фиксацией SUCCEEDED координатор проверяет: перечень не пустой,
-- все записи VERIFIED, файловая фиксация завершена; статус сеанса и PASSED
-- для INITIAL сохраняются одной транзакцией. SQLite не контролирует SSD.
