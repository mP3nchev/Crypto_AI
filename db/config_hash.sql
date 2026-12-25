select md5((to_jsonb(c)-'balance'-'cursor_ms'-'paused'-'since_at'-'enabled')::text) from crypto_b5.paper_config c where run_id='b4'
