# Public Plex Home source excerpts

Checked 2026-09-27. Short quotations below; conclusions and limits are in README.md. sources.json records fetched document hashes.

## home

https://support.plex.tv/articles/203815766-what-is-plex-home/

> Plex Pass users can also add regular Plex accounts to the home in addition to creating managed users (still bound by 15 total member limit)

## home-setup

https://support.plex.tv/articles/204234323-creating-a-plex-home/

> Regular Plex accounts will be sent an invitation to the Home, which they can accept either via the invitation email that’s automatically sent or in the Plex Home settings, when signed into their account. If they are a new friend you have also just granted access to, be aware they will be sent two separate emails (for being invited to the Plex Home and for the library access).

## library-access

https://support.plex.tv/articles/201105738-creating-and-managing-server-shares/

> For each server, you can choose whether or not to share content with the account.

## switching

https://support.plex.tv/articles/204232453-fast-user-switching/

> Members of a Plex Home can have a PIN code set on their account.

> you launch a supported app that was previously last signed in to a protected user

> In the General Settings of Plex Player apps full regular accounts can choose to skip pin entry and automatically sign into the last used Home account for any given app.

## home-security

https://support.plex.tv/articles/203948786-plex-home-security-changes/

> Any Plex apps or devices you use to connect with the Server must be signed into a Plex account, whether the app/device is online or offline.

## home-consequences

https://support.plex.tv/articles/203960236-consequences-of-being-in-a-plex-home/

> Regular Plex Accounts can have shares from other people outside the Home

> In order to use Fast User Switching to switch between members of a Plex Home, you must have an active internet connection.

## account-api

https://developer.plex.tv/pms/

> Once you have a JWT token, use it exactly like the old tokens in the X-Plex-Token header.

> The scope field in your device JWT should contain comma-separated values for the user data you need included in the JWT:

> The response will be a JSON document which will contain available PMS instances, the accessToken used in communication with this PMS, and the list of connection URLs where the PMS may be contacted.
