"""Shared token-verification setting for the Amazon Cognito adapter (services/cognito_auth.py)."""

# Tolerance for clock differences when checking "iat"/"exp". PyJWT rejects a
# token whose "iat" is even 1 s in the future, and wall clocks do step
# backwards (pods on different nodes drift). Without leeway a just-issued token
# can fail with "The token is not yet valid (iat)".
CLOCK_SKEW_LEEWAY_SECONDS = 30
