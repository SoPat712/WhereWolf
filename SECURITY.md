# Security

## Reporting a vulnerability

Please don't open a public issue for a security problem. Email **wherewolf@joshpatra.me**, or use GitHub's
[private vulnerability reporting](https://github.com/SoPat712/WhereWolf/security/advisories/new). Include:

- what the problem is and what someone could do with it,
- the steps or a proof of concept,
- the WhereWolf version or commit, and your iOS version.

Never send real location history or working credentials.

## Scope

WhereWolf runs on your phone and talks only to the server you configure. Problems with how it stores locations and
credentials, checks certificates, handles setup links and QR codes, applies settings sent by a server, or shares data
with its widgets, Live Activities and watch app are in scope. Problems in Dawarich, Home Assistant or another server
belong to that project.

WhereWolf allows plain HTTP because many people run a server at home. Anyone on the same network can read HTTP traffic,
so use HTTPS wherever you can. That it is allowed is not a vulnerability.

## Supported versions

Fixes go into the latest release and `main`.
