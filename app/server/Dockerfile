# Server image: used by BOTH the API service and the worker service
# (same image, different command -> one build, two roles).
FROM python:3.13-slim

ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY *.py schema_sqlite.sql ./

# Run as a non-root user (container hardening)
RUN useradd -r -u 10001 appuser && chown -R appuser /app
USER appuser

EXPOSE 8000
# Health checks are defined by the ALB target group and the ECS task definition.

# Default = API. The worker task overrides the command with: python worker.py
CMD ["gunicorn", "--preload", "-w", "2", "--threads", "4", "-b", "0.0.0.0:8000", "--access-logfile", "-", "app:app"]
