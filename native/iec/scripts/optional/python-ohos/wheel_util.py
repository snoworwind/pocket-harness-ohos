"""Compatibility exports for code using wheel.util before wheel 0.48."""

from .wheelfile import log, urlsafe_b64decode, urlsafe_b64encode

__all__ = ["log", "urlsafe_b64decode", "urlsafe_b64encode"]
