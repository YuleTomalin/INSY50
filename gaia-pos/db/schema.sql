-- ============================================================================
-- GAIA Database Schema (SQLite)
-- ============================================================================

PRAGMA foreign_keys = ON;

-- 1. POS Core: Menu Items
CREATE TABLE IF NOT EXISTS menu_items (
    item_id     INTEGER PRIMARY KEY AUTOINCREMENT,
    name        TEXT NOT NULL UNIQUE,
    category    TEXT NOT NULL,          -- e.g., 'Main', 'Side', 'Beverage'
    price       REAL NOT NULL CHECK (price >= 0),
    is_active   INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0, 1))
);

-- 2. POS Core: Orders (Authoritative Server State)
CREATE TABLE IF NOT EXISTS orders (
    order_id     INTEGER PRIMARY KEY AUTOINCREMENT,
    table_label  TEXT NOT NULL,         -- e.g., 'Counter-1', 'Table-04'
    server_state TEXT NOT NULL DEFAULT 'QUEUED'
                 CHECK (server_state IN ('QUEUED', 'PREPARING', 'READY', 'SERVED', 'CANCELLED')),
    total_amount REAL NOT NULL DEFAULT 0.0,
    created_at   REAL NOT NULL,         -- Unix epoch ms
    updated_at   REAL NOT NULL          -- Unix epoch ms
);

-- 3. POS Core: Order Line Items
CREATE TABLE IF NOT EXISTS order_items (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    order_id    INTEGER NOT NULL,
    item_id     INTEGER NOT NULL,
    quantity    INTEGER NOT NULL CHECK (quantity > 0),
    unit_price  REAL NOT NULL,
    FOREIGN KEY (order_id) REFERENCES orders(order_id) ON DELETE CASCADE,
    FOREIGN KEY (item_id)  REFERENCES menu_items(item_id)
);

-- 4. Order State Audit History
CREATE TABLE IF NOT EXISTS order_state_history (
    history_id  INTEGER PRIMARY KEY AUTOINCREMENT,
    order_id    INTEGER NOT NULL,
    prev_state  TEXT,
    new_state   TEXT NOT NULL,
    changed_by  TEXT NOT NULL,          -- 'POS' or 'KDS'
    changed_at  REAL NOT NULL,          -- Server epoch ms
    FOREIGN KEY (order_id) REFERENCES orders(order_id) ON DELETE CASCADE
);

-- 5. Telemetry & Desynchronization Logs (Paper Objectives 1 & 2)
CREATE TABLE IF NOT EXISTS transaction_logs (
    tx_id         INTEGER PRIMARY KEY AUTOINCREMENT,
    order_id      INTEGER,              -- Nullable for non-order actions (e.g., menu fetch)
    terminal_type TEXT NOT NULL CHECK (terminal_type IN ('POS', 'KDS', 'LOAD_TEST')),
    action_type   TEXT NOT NULL,        -- e.g., 'CREATE_ORDER', 'UPDATE_STATE', 'SYNC_CHECK'
    t_client      REAL NOT NULL,        -- T_C: Client initiation timestamp (epoch ms)
    t_server      REAL NOT NULL,        -- T_S: Server completion timestamp (epoch ms)
    latency_ms    REAL NOT NULL,        -- z_t = L_t = T_S - T_C
    s_client      TEXT NOT NULL,        -- S_client(t): UI state at time t
    s_server      TEXT NOT NULL,        -- S_server(t): Authoritative DB state at time t
    sdi_d         INTEGER NOT NULL CHECK (sdi_d IN (0, 1)), -- D(t) = 1[S_client != S_server]
    FOREIGN KEY (order_id) REFERENCES orders(order_id) ON DELETE SET NULL
);

-- 6. Kalman Filter Configuration Runs (Supports tuning Q, R, tau in Phase 6)
CREATE TABLE IF NOT EXISTS kf_runs (
    run_id        INTEGER PRIMARY KEY AUTOINCREMENT,
    run_label     TEXT NOT NULL,
    q_var         REAL NOT NULL,        -- Process noise variance Q = Var(q_t)
    r_var         REAL NOT NULL,        -- Measurement noise variance R = Var(w_t)
    x_init        REAL NOT NULL,        -- Initial latency estimate x_hat_0
    p_init        REAL NOT NULL,        -- Initial estimation variance P_0
    threshold_tau REAL NOT NULL,        -- Standardized innovation cutoff (e.g., 3.0)
    created_at    REAL NOT NULL
);

-- 7. Kalman Filter Diagnostics Output (Paper Objective 3)
CREATE TABLE IF NOT EXISTS kf_diagnostics (
    diag_id           INTEGER PRIMARY KEY AUTOINCREMENT,
    run_id            INTEGER NOT NULL,
    tx_id             INTEGER NOT NULL,
    x_pred            REAL NOT NULL,    -- x_hat_{t|t-1}
    p_pred            REAL NOT NULL,    -- P_{t|t-1}
    innovation_v      REAL NOT NULL,    -- v_t = z_t - x_hat_{t|t-1}
    innovation_var_s  REAL NOT NULL,    -- S_t = P_{t|t-1} + R
    kalman_gain_k     REAL NOT NULL,    -- K_t = P_{t|t-1} / S_t
    kalman_correction REAL NOT NULL,    -- Delta_t = K_t * v_t
    x_est             REAL NOT NULL,    -- x_hat_{t|t}
    p_est             REAL NOT NULL,    -- P_{t|t}
    std_innovation_r  REAL NOT NULL,    -- r_t = v_t / sqrt(S_t)
    anomaly_class     TEXT NOT NULL CHECK (
        anomaly_class IN (
            'NORMAL',
            'ANOMALOUS_LATENCY',
            'ANOMALOUS_DESYNC',
            'LATENCY_INDUCED_DESYNC'
        )
    ),
    FOREIGN KEY (run_id) REFERENCES kf_runs(run_id) ON DELETE CASCADE,
    FOREIGN KEY (tx_id)  REFERENCES transaction_logs(tx_id) ON DELETE CASCADE,
    UNIQUE (run_id, tx_id)
);

-- Indexes for fast chronological extraction by Julia
CREATE INDEX IF NOT EXISTS idx_tx_logs_t_server ON transaction_logs(t_server);
CREATE INDEX IF NOT EXISTS idx_tx_logs_order    ON transaction_logs(order_id);
CREATE INDEX IF NOT EXISTS idx_kf_diag_run_tx   ON kf_diagnostics(run_id, tx_id);