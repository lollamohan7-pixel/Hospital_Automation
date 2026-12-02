# System Architecture

```mermaid
flowchart TD
    A[Patient] --> B[Frontend Intake Form]
    B --> C[n8n Webhook]
    C --> D[Input Validation]
    D --> E[Triage Classification]
    E --> F[Department Routing]
    F --> G[Duplicate Detection]
    G --> H[(PostgreSQL Database)]
    H --> I[Appointment Operations]
    H --> J[Audit Logs]
    H --> K[Dashboard]
    E --> L[Admin Escalation]
```

Components:
- Frontend: HTML, CSS and JavaScript
- Automation: n8n
- Database: PostgreSQL
- Deployment: Docker and configured hosting environment

Patient data must be handled securely. Triage automation is administrative support, not medical diagnosis or treatment.
