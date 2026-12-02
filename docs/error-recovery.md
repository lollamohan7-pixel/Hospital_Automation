# Error Handling and Recovery

1. Validate required fields before database persistence.
2. Reject invalid dates and malformed input.
3. Route incomplete submissions for manual review.
4. Prevent repeated intake records within the configured 24-hour duplicate window.
5. Log workflow and database errors.
6. Retry transient failures only with safe duplicate protection.
7. If automation is unavailable, use an approved manual intake process.
8. Reconcile manually captured requests after service restoration.
9. Verify database records and audit history after recovery.

Never treat an automation failure as confirmation that a patient request was received.
