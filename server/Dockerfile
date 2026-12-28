FROM python:3.12-slim
WORKDIR /srv
COPY *.py ./
COPY data ./data
COPY web ./web
RUN mkdir -p data/cells && chown nobody data/cells
ENV PYTHONUNBUFFERED=1 PORT=10000
USER nobody
CMD ["python", "app.py"]
