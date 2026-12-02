# Test Cases

Use synthetic patient data only.

| ID | Test scenario | Expected result |
|---|---|---|
| TC01 | Valid patient intake | Request accepted |
| TC02 | Missing patient name | Validation error or manual review |
| TC03 | Invalid date of birth | Validation error |
| TC04 | Impossible date such as 2020-99-99 | Rejected |
| TC05 | Future date of birth | Rejected |
| TC06 | Invalid phone number | Validation error or manual review |
| TC07 | Duplicate submission within 24 hours | Existing reference returned |
| TC08 | New appointment enquiry | Correct department routing |
| TC09 | General enquiry | General department routing |
| TC10 | Critical red-flag input | Admin escalation according to approved rules |
| TC11 | PostgreSQL unavailable | Error logged and recovery path used |
| TC12 | Dashboard request | Correct request metrics displayed |
| TC13 | Appointment follow-up | Correct appointment status maintained |
| TC14 | Invalid preferred date | Validation error or manual review |

All tests must be executed after deployment. Do not use real patient information.
