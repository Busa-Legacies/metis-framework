"""Shared structured logging for metis-os (task #6490).

Most of the repo's modules emit operational output with bare ``print()``, which
makes logs unlevelled and unfilterable. This is the shared logger those modules
should adopt: ``get_logger(name)`` returns a configured, *idempotent* logger that
writes single-line structured records:

    <iso-timestamp> <LEVEL> <logger-name> <message> key=value key=value

Any ``extra={...}`` fields passed to a logging call are appended as ``key=value``
pairs, so structured context survives into the log line without a JSON dependency.

Level resolution order: the explicit ``level`` argument, else the ``METIS_LOG_LEVEL``
environment variable (a name like ``"DEBUG"`` or an int), else INFO.

Stdlib ``logging`` only — no third-party dependency, so every lane/machine can
import it. Companion module: :mod:`errors` (typed error hierarchy, same task).
"""
from __future__ import annotations

import logging
import os
import sys
from typing import Optional, TextIO, Union

__all__ = ["StructuredFormatter", "get_logger", "configure"]

_DEFAULT_LEVEL = logging.INFO

# LogRecord attributes that are structural, never user-supplied "extra" fields.
_RESERVED = set(logging.makeLogRecord({}).__dict__) | {"message", "asctime", "taskName"}


class StructuredFormatter(logging.Formatter):
    """Format a record as one line, appending any ``extra`` fields as ``key=value``."""

    default_time_format = "%Y-%m-%dT%H:%M:%S"

    def format(self, record: logging.LogRecord) -> str:
        line = (
            f"{self.formatTime(record)} {record.levelname} "
            f"{record.name} {record.getMessage()}"
        )
        extras = [
            f"{k}={v}"
            for k, v in record.__dict__.items()
            if k not in _RESERVED and not k.startswith("_")
        ]
        if extras:
            line = f"{line} " + " ".join(extras)
        if record.exc_info:
            line = f"{line}\n{self.formatException(record.exc_info)}"
        return line


def _resolve_level(level: Union[int, str, None]) -> int:
    """Resolve a level from the arg, else METIS_LOG_LEVEL, else INFO."""
    if level is None:
        level = os.environ.get("METIS_LOG_LEVEL")
    if level is None:
        return _DEFAULT_LEVEL
    if isinstance(level, int):
        return level
    named = logging.getLevelName(str(level).upper())
    return named if isinstance(named, int) else _DEFAULT_LEVEL


def _make_handler(stream: Optional[TextIO] = None) -> logging.Handler:
    handler = logging.StreamHandler(stream or sys.stderr)
    handler.setFormatter(StructuredFormatter())
    handler._metis = True  # type: ignore[attr-defined]  # marker for idempotency
    return handler


def get_logger(
    name: str,
    *,
    level: Union[int, str, None] = None,
    stream: Optional[TextIO] = None,
) -> logging.Logger:
    """Return a configured logger for ``name``.

    Idempotent: calling this repeatedly for the same name never stacks duplicate
    handlers (so a module imported many times does not multiply its log lines).

    ``stream`` defaults to stderr. Pass ``sys.stdout`` for a launchd-run daemon
    whose plist splits StandardOutPath/StandardErrorPath and whose operational
    lines historically went to stdout (queue-runner), so migrating its print()
    calls does not move them to a different log file.
    """
    logger = logging.getLogger(name)
    logger.setLevel(_resolve_level(level))
    if not any(getattr(h, "_metis", False) for h in logger.handlers):
        logger.addHandler(_make_handler(stream))
        logger.propagate = False  # our handler already writes; avoid double-logging
    return logger


def configure(stream: Optional[TextIO] = None, level: Union[int, str, None] = None) -> None:
    """Install the structured handler on the root logger, once (idempotent)."""
    root = logging.getLogger()
    root.setLevel(_resolve_level(level))
    if not any(getattr(h, "_metis", False) for h in root.handlers):
        root.addHandler(_make_handler(stream))
