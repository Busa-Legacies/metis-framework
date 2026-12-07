"""Typed error hierarchy for metis-os (task #6490).

Bare ``raise Exception(...)`` / ``except Exception`` throughout the repo loses the
distinction between a bad config, a dead upstream, and corrupt data, so callers
cannot react differently. These typed errors carry an optional ``context`` dict
that survives into the message, and :func:`error_context` attaches structured
context to whatever propagates out of a block.

Stdlib only. Companion module: :mod:`log` (structured logging, same task).
"""
from __future__ import annotations

from contextlib import contextmanager
from typing import Any, Iterator, Optional

__all__ = [
    "MetisError",
    "ConfigError",
    "ExternalServiceError",
    "DataIntegrityError",
    "error_context",
]


class MetisError(Exception):
    """Base class for metis-os errors, carrying an optional ``context`` dict."""

    def __init__(self, *args: Any, context: Optional[dict] = None) -> None:
        super().__init__(*args)
        self.context: dict = dict(context) if context else {}

    def __str__(self) -> str:
        base = super().__str__()
        if not self.context:
            return base
        return f"{base} {self.context}" if base else str(self.context)


class ConfigError(MetisError):
    """A configuration value is missing, malformed, or contradictory."""


class ExternalServiceError(MetisError):
    """An external dependency (HTTP API, lane, DB) failed or was unreachable."""


class DataIntegrityError(MetisError):
    """Persisted or in-flight data violated an invariant it must uphold."""


@contextmanager
def error_context(**fields: Any) -> Iterator[None]:
    """Attach ``fields`` to any exception leaving the block, then re-raise.

    The fields are merged into the exception's ``.context`` dict (created if
    absent); values already present on the exception win over these defaults, so
    an inner ``error_context`` is not clobbered by an outer one.
    """
    try:
        yield
    except BaseException as exc:  # noqa: BLE001 — we re-raise; we only annotate
        existing = getattr(exc, "context", None)
        merged = dict(fields)
        if isinstance(existing, dict):
            merged.update(existing)
        try:
            exc.context = merged  # type: ignore[attr-defined]
        except (AttributeError, TypeError):
            pass  # some builtins forbid attribute assignment; annotate best-effort
        raise
