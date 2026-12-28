FROM python:3.12-slim
WORKDIR /app
RUN pip install --no-cache-dir --disable-pip-version-check discord.py==2.7.1
COPY discord-bridge.py .
COPY discord-gateway/gateway.py discord-gateway/
USER 10001:10001
CMD ["python", "-Bu", "discord-gateway/gateway.py"]
