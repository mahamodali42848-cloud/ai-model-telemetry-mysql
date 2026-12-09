CREATE DATABASE IF NOT EXISTS ai_telemetry_db;
USE ai_telemetry_db;

-- 1. Models Catalog (Tracks different LLMs and their pricing per 1K tokens)
CREATE TABLE ai_models (
    model_id INT AUTO_INCREMENT PRIMARY KEY,
    model_name VARCHAR(100) NOT NULL UNIQUE,
    provider VARCHAR(50) NOT NULL,
    input_cost_per_1k DECIMAL(10, 6) NOT NULL,
    output_cost_per_1k DECIMAL(10, 6) NOT NULL,
    context_window INT NOT NULL,
    is_active BOOLEAN DEFAULT TRUE
);

-- 2. Application Tenants / Teams using the AI endpoints
CREATE TABLE app_workspaces (
    workspace_id INT AUTO_INCREMENT PRIMARY KEY,
    workspace_name VARCHAR(100) NOT NULL,
    department VARCHAR(50) NOT NULL,
    monthly_budget_usd DECIMAL(10, 2) NOT NULL,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

-- 3. Prompt Templates (Versioned prompts to compare A/B performance)
CREATE TABLE prompt_versions (
    prompt_id INT AUTO_INCREMENT PRIMARY KEY,
    task_category VARCHAR(50) NOT NULL, -- e.g., 'SQL_Generation', 'Summarization', 'RAG_QA'
    version_tag VARCHAR(20) NOT NULL,
    system_prompt_hash CHAR(64) NOT NULL,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

-- 4. Inference Logs (Core fact table tracking every API call)
CREATE TABLE inference_logs (
    request_id BIGINT AUTO_INCREMENT PRIMARY KEY,
    workspace_id INT NOT NULL,
    model_id INT NOT NULL,
    prompt_id INT NOT NULL,
    input_tokens INT NOT NULL,
    output_tokens INT NOT NULL,
    latency_ms INT NOT NULL,
    status_code INT NOT NULL, -- 200 = Success, 429 = Rate Limit, 500 = Error
    confidence_score DECIMAL(4, 3), -- Model self-reported or evaluator confidence (0.000 to 1.000)
    request_timestamp TIMESTAMP NOT NULL,
    metadata JSON, -- Stores tags like {"region": "ap-south-1", "cache_hit": true}
    FOREIGN KEY (workspace_id) REFERENCES app_workspaces(workspace_id),
    FOREIGN KEY (model_id) REFERENCES ai_models(model_id),
    FOREIGN KEY (prompt_id) REFERENCES prompt_versions(prompt_id),
    INDEX idx_timestamp (request_timestamp),
    INDEX idx_model_status (model_id, status_code)
);

-- 5. Human-in-the-Loop (HITL) Quality Evaluations
CREATE TABLE quality_evaluations (
    eval_id BIGINT AUTO_INCREMENT PRIMARY KEY,
    request_id BIGINT NOT NULL UNIQUE,
    user_rating TINYINT CHECK (user_rating BETWEEN 1 AND 5),
    hallucination_flag BOOLEAN DEFAULT FALSE,
    reviewer_notes VARCHAR(255),
    evaluated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (request_id) REFERENCES inference_logs(request_id)
);


USE ai_telemetry_db;

INSERT INTO ai_models (model_name, provider, input_cost_per_1k, output_cost_per_1k, context_window) VALUES
('gemini-2.5-pro', 'Google', 0.001250, 0.005000, 2000000),
('gemini-2.5-flash', 'Google', 0.000075, 0.000300, 1000000),
('gpt-4o', 'OpenAI', 0.002500, 0.010000, 128000),
('claude-3-7-sonnet', 'Anthropic', 0.003000, 0.015000, 200000);

INSERT INTO app_workspaces (workspace_name, department, monthly_budget_usd) VALUES
('Customer_Support_Bot', 'Operations', 500.00),
('Internal_BI_Copilot', 'Data_Analytics', 1200.00),
('Code_Review_Assistant', 'Engineering', 800.00);

INSERT INTO prompt_versions (task_category, version_tag, system_prompt_hash) VALUES
('RAG_QA', 'v1.0', 'a1b2c3d4e5f60001'),
('RAG_QA', 'v1.1-concise', 'a1b2c3d4e5f60002'),
('SQL_Generation', 'v2.0-schema-aware', 'f6e5d4c3b2a10003');

INSERT INTO inference_logs 
(workspace_id, model_id, prompt_id, input_tokens, output_tokens, latency_ms, status_code, confidence_score, request_timestamp, metadata) VALUES
(1, 2, 1, 1450, 320, 410, 200, 0.940, '2026-12-01 09:15:00', '{"region": "ap-south-1", "cache_hit": false}'),
(1, 2, 2, 1100, 180, 290, 200, 0.965, '2026-12-01 10:30:00', '{"region": "ap-south-1", "cache_hit": true}'),
(2, 1, 3, 4200, 850, 1850, 200, 0.910, '2026-12-02 11:05:00', '{"region": "us-east-1", "cache_hit": false}'),
(2, 3, 3, 4200, 910, 2400, 200, 0.880, '2026-12-02 14:20:00', '{"region": "us-east-1", "cache_hit": false}'),
(3, 4, 3, 6500, 1200, 3100, 429, NULL, '2026-12-03 16:45:00', '{"region": "eu-west-1", "retry_count": 2}'),
(2, 1, 3, 5100, 940, 1920, 200, 0.720, '2026-12-04 09:50:00', '{"region": "ap-south-1", "cache_hit": false}'),
(1, 2, 2, 980, 150, 260, 200, 0.980, '2026-12-05 12:10:00', '{"region": "ap-south-1", "cache_hit": true}');

INSERT INTO quality_evaluations (request_id, user_rating, hallucination_flag, reviewer_notes) VALUES
(1, 4, FALSE, 'Accurate answer but slightly verbose'),
(2, 5, FALSE, 'v1.1 prompt cut tokens and improved clarity'),
(3, 5, FALSE, 'Valid complex JOIN query generated'),
(4, 3, TRUE, 'Invented a non-existent column name'),
(6, 2, TRUE, 'Confidence dropped below 0.75 threshold; wrong aggregation');


USE ai_telemetry_db;

-- Query 1: Exact Cost & Budget Burn Rate per Workspace (CTEs + Joins)
WITH request_costs AS (
    SELECT 
        l.workspace_id,
        w.workspace_name,
        w.monthly_budget_usd,
        ROUND((l.input_tokens / 1000) * m.input_cost_per_1k + 
              (l.output_tokens / 1000) * m.output_cost_per_1k, 6) AS call_cost_usd
    FROM inference_logs l
    JOIN ai_models m ON l.model_id = m.model_id
    JOIN app_workspaces w ON l.workspace_id = w.workspace_id
    WHERE l.status_code = 200
)
SELECT 
    workspace_name,
    COUNT(*) AS successful_calls,
    ROUND(SUM(call_cost_usd), 4) AS total_spend_usd,
    monthly_budget_usd,
    ROUND((SUM(call_cost_usd) / monthly_budget_usd) * 100, 2) AS budget_utilized_pct
FROM request_costs
GROUP BY workspace_id, workspace_name, monthly_budget_usd
ORDER BY total_spend_usd DESC;

-- Query 2: A/B Testing Prompt Versions (Token Savings & Latency Reduction)
SELECT 
    p.task_category,
    p.version_tag,
    COUNT(l.request_id) AS total_runs,
    ROUND(AVG(l.input_tokens + l.output_tokens), 0) AS avg_total_tokens,
    ROUND(AVG(l.latency_ms), 0) AS avg_latency_ms,
    ROUND(AVG(q.user_rating), 2) AS avg_user_rating
FROM prompt_versions p
JOIN inference_logs l ON p.prompt_id = l.prompt_id
LEFT JOIN quality_evaluations q ON l.request_id = q.request_id
WHERE l.status_code = 200
GROUP BY p.task_category, p.version_tag
ORDER BY p.task_category, avg_user_rating DESC;

-- Query 3: Model Drift & Hallucination Alerting (Window Functions + Rolling Average)
SELECT 
    l.request_id,
    m.model_name,
    l.request_timestamp,
    l.confidence_score,
    ROUND(AVG(l.confidence_score) OVER (
        PARTITION BY m.model_name 
        ORDER BY l.request_timestamp 
        ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
    ), 3) AS rolling_3_call_confidence,
    q.hallucination_flag
FROM inference_logs l
JOIN ai_models m ON l.model_id = m.model_id
LEFT JOIN quality_evaluations q ON l.request_id = q.request_id
WHERE l.status_code = 200;

-- Query 4: Cache Hit vs. Miss Latency Impact (JSON Extraction)
SELECT 
    JSON_UNQUOTE(JSON_EXTRACT(metadata, '$.cache_hit')) AS is_cache_hit,
    COUNT(*) AS request_count,
    ROUND(AVG(latency_ms), 1) AS avg_latency_ms,
    MIN(latency_ms) AS fastest_ms,
    MAX(latency_ms) AS slowest_ms
FROM inference_logs
WHERE status_code = 200
GROUP BY is_cache_hit;
