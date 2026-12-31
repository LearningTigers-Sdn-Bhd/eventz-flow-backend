# RSVP invitations

The organizer enters emails, EventzFlow sends an invitation, and each person accepts or declines.
Nobody has to register first, so people who decline without registering are still on record.

Turn it on per event with `use_rsvp` (Event Features, "RSVP Invitations"). This is separate from the
RSVP step after an application is approved (`TicketApplication`) and from wedding guest RSVPs (`Visitor`).

## How it behaves

- One record per person per event (`rsvp_invitations`, unique by email). `rsvp_responses` keeps every answer.
- Besides email, name and phone, an invitation holds answers to the event's own custom fields (`Rsvp::CustomFields`):
  `events.labels_data`, plus the fields of its open registration forms and their ticket types. They prefill the
  registration form after Accept, and the person can still change them.
- Groups shown to organizers: no reply, accepted but not registered, registered, declined.
- The personal link is `FRONTEND_URL/rsvp/<signed token>`. Opening it records nothing; the person confirms on the page.
  Deleting the invitation makes the link stop working.
- With `rsvp_page_url` in RSVP settings, the link is `<rsvp_page_url>/<signed token>` on the event's own website instead.
  That site must have the page (SMEPPS does, at `/rsvp/[token]`), use the public RSVP API and send people who accept to its
  own registration with `?rsvp=<token>`. Its domain must be allowed in `config/initializers/cors.rb`.
- **Accept** leads to the registration page with `?rsvp=<token>`: the address in RSVP settings, else the event's
  public registration form. The registration call may pass `rsvp_token` to link the ticket. Without it,
  a new ticket is linked when its email matches.
- **Decline** cancels a free ticket. Accepting again restores it if there is still room, and emails the ticket again.
  A paid ticket, or one whose email is on several tickets, is left alone and flagged on the Declined page.
- Sending only reaches people who were not invited yet. Others are only reminded if their group is
  listed in `remind` (for example `["no_reply"]`), which the panel asks to confirm.
- Nothing is sent for a draft event, after replies close, or to someone messaged in the last 5 minutes.
- Email and WhatsApp messages carry different links. Correcting an email address or phone number stops the link sent
  to the old one and counts as not messaged on that channel; the other channel's link keeps working. A corrected phone
  number also gives the person a new `invitation_id`, so buttons in the old WhatsApp message are answered with 404.
- Only org owners get the personal links; event admins see the list without them.
- A new ticket goes to the invitation with its email first, and only then to the personal link that was used,
  because links get forwarded.
- The list shows the newest email's real result from the email log (`email_deliveries`). Someone is sent a
  reminder only if an earlier message got through; after a failure they get the invitation again.
- Answers are refused after the reply deadline, after the event ends, if the event is cancelled, and
  a decline is refused after check-in. The newest answer wins across email and WhatsApp.
- Org owners add people, send and change settings. Event admins can view and export.

## WhatsApp contract

This format is defined by EventzFlow. **SalesCatalyst has not confirmed it yet**, so its workflow must be set up
to match, or this side adjusted once its documentation is available.

Both directions are signed with the event's secret (RSVP settings, "Generate secret"):

```
X-EventzFlow-Timestamp: <unix seconds>
X-EventzFlow-Signature: hex(HMAC-SHA256(secret, "<timestamp>.<raw body>"))
```

### EventzFlow to WhatsApp service

`POST` to the webhook address in RSVP settings, one request per person. Answer with any 2xx. Timeouts, 429 and 5xx
are retried up to 5 times with the same `webhook_id`; other answers mark the message as failed.

```json
{
  "event_type": "rsvp.invitation",
  "webhook_id": "uuid",
  "timestamp": "2026-12-31T10:00:00+08:00",
  "api_version": "v1",
  "data": {
    "invitation_id": "uuid",
    "name": "Aina", "phone": "+60123456789", "email": "aina@example.com",
    "status": "no_reply",
    "rsvp_url": "https://.../rsvp/<token>?via=whatsapp",
    "accept_url": "https://.../rsvp/<token>?answer=accept&via=whatsapp",
    "decline_url": "https://.../rsvp/<token>?answer=decline&via=whatsapp",
    "event": { "id": 60, "title": "...", "start_date": "...", "end_date": "...", "venue_name": "...", "venue_address": "..." }
  }
}
```

`event_type` is `rsvp.reminder` when the person was already contacted. `status` is `no_reply`, `accepted`
(not registered yet), `registered` or `declined`.

### WhatsApp service to EventzFlow

`POST /v1/public/events/<event id>/rsvp_webhook`, signed as above and at most 5 minutes old.

```json
{ "invitation_id": "uuid", "answer": "accept", "reply_id": "unique id", "reason": "optional", "replied_at": "2026-12-31T10:05:00+08:00" }
```

`answer` is `accept` or `decline`. `reply_id` makes repeats safe. A `200` returns `outcome` (`recorded`, `duplicate`
or `outdated`), the new `status`, and `registration_url` when the person still has to register, so send them that link.
`422` means a bad signature, a bad body or a refused answer (`message` says why); `404` means an unknown invitation.

If the service cannot call back, its buttons can simply open `accept_url` and `decline_url`.
