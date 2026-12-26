# tei-reranker (evilbot, RTX 3070)

Hugging Face Text Embeddings Inference serving `cross-encoder/ms-marco-MiniLM-L-6-v2`
for Hindsight recall reranking.

## Why

Measured 2026-12-25 with Hindsight idle: 34 recalls over 10 real queries took 3.8-17.6 s,
and the CPU reranker was 95-98% of each one. Hindsight reranks up to 300 candidates at
every budget level (`HINDSIGHT_API_RERANKER_MAX_CANDIDATES=300`). Cutting candidates
changes results a lot (cap 200 keeps only ~92% of the top 10, cap 100 ~79%), because the
reranker often lifts the right fact from first-pass rank 200+. Moving the same model to the
GPU keeps the ranking and should bring the rerank step under a second.

Hindsight v0.10.2 supports it natively (`RemoteTEICrossEncoder`, POST `/rerank`). TEI
returns sigmoid scores by default, which is what sentence-transformers' CrossEncoder
returns for this single-label model, so score scales match the CPU path.

## VRAM

3070 at rest (2026-12-26): 163 MiB used (ComfyUI idle). This model is ~90 MB of
weights; with the CUDA context expect roughly 0.4-0.8 GB resident. ComfyUI and ollama
load models on demand, so a big SDXL/LLM job now has ~0.5 GB less headroom.

## Deploy (root on evilbot)

    mkdir -p /opt/tei-reranker
    cp inference/tei-reranker/compose.yaml /opt/tei-reranker/compose.yaml
    docker compose -f /opt/tei-reranker/compose.yaml up -d
    curl -s 127.0.0.1:8081/rerank -H 'Content-Type: application/json' \
      -d '{"query":"pullup session log format","texts":["pullups 12, 2, 3","grocery list"]}'
    nvidia-smi --query-compute-apps=pid,process_name,used_memory --format=csv

## Hindsight side (root on CT 800)

Append to `/etc/hindsight/hindsight.env`:

    HINDSIGHT_API_RERANKER_PROVIDER=tei
    HINDSIGHT_API_RERANKER_TEI_URL=http://192.168.0.145:8081

then `docker compose -f /opt/hindsight/compose.yaml up -d --force-recreate`.

## Failure mode and rollback

If evilbot or the container is down, Hindsight's TEI reranker raises and recall fails
(it does not fall back to CPU). Rollback = delete the two lines above and force-recreate
Hindsight; the CPU reranker comes back unchanged.
