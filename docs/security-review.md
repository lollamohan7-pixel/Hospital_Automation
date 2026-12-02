# Security and Privacy Review

- Use synthetic data during development and testing.
- Keep .env and all credentials out of Git.
- Use environment variables for database credentials.
- Restrict access to the n8n editor.
- Protect patient and admin interfaces with authentication and authorization.
- Use HTTPS for public deployment.
- Restrict database network access.
- Avoid logging unnecessary patient information.
- Define data retention and deletion procedures.
- Back up the database securely.
- Review access permissions before production use.
- Ensure emergency escalation follows clinic-approved procedures.

Outstanding verification:
- Confirm authentication and role-based authorization.
- Confirm TLS and production secret configuration.
- Confirm backup, retention and deletion policies.
- Confirm n8n encryption key and persistent storage.

This project is not ready for real patient data until these controls are verified.
