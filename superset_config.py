# Superset Configuration for EpiTrack
import os
from datetime import timedelta

# Generate a secure secret key
SECRET_KEY = 'epitrack-dev-' + os.urandom(24).hex()

# Database
SQLALCHEMY_DATABASE_URI = 'sqlite:////tmp/superset.db'

# Caching
CACHE_CONFIG = {
    'CACHE_TYPE': 'simple',
    'CACHE_DEFAULT_TIMEOUT': 300,
}

# Feature flags
FEATURE_FLAGS = {
    'ENABLE_TEMPLATE_PROCESSING': True,
    'ALLOW_DB_CONNECTION_EDIT': True,
}

# Suppress warnings
SUPPRESS_LOG_FOR_DATA_API = False

# Default roles
AUTH_ROLE_ADMIN = 'Admin'
AUTH_ROLE_PUBLIC = 'Public'

# TimeZone
TIMEZONE = 'UTC'

# Development-friendly session/CORS/CSRF settings (remove in production)
SESSION_COOKIE_SAMESITE = None
SESSION_COOKIE_SECURE = True
SESSION_COOKIE_HTTPONLY = True
ENABLE_PROXY_FIX = True
PROXY_FIX_CONFIG = {
    'x_for': 1,
    'x_proto': 1,
    'x_host': 1,
    'x_port': 1,
    'x_prefix': 1,
}

# Allow cross-origin requests for dev
ENABLE_CORS = True
CORS_OPTIONS = {
    'supports_credentials': True,
}

# Disable server-side CSRF enforcement for API during local dev (dev-only)
WTF_CSRF_ENABLED = False

# Allow templates to reference remote resources (dev)
ENABLE_TEMPLATE_PROCESSING = True
