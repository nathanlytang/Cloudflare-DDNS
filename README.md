<p align="center">
    <a href="https://github.com/nathanlytang/cloudflare-ddns" alt="Repo Size">
        <img src="https://img.shields.io/github/repo-size/nathanlytang/cloudflare-ddns" /></a>
    <a href="https://github.com/nathanlytang/cloudflare-ddns" alt="License">
        <img src="https://img.shields.io/github/license/nathanlytang/cloudflare-ddns" /></a>
    <a href="https://github.com/nathanlytang/cloudflare-ddns" alt="Language">
	<img src="https://img.shields.io/github/languages/top/nathanlytang/cloudflare-ddns" /></a>
</p>


# Cloudflare-DDNS

Cloudflare-DDNS is a dynamic DNS client to automatically update Cloudflare's DNS service as your public IP address changes using Cloudflare's API v4 -- no need for a third party dynamic DNS service.  The client will run in most shells, and is best suited to run as a cron job.

## Features

* Easy entry management.  All your records are placed in one file, making it easy to see what is being updated.
* Update multiple records at once.  By placing all your records in one file, you only have to run the service once to update all your entries.

## API Token
You can create an API token here under your [Profile/Api tokens](https://dash.cloudflare.com/profile/api-tokens).
It's recommended to use the "Edit zone DNS" template.

## Setup

1. Install the script
    `
    curl https://raw.githubusercontent.com/nathanlytang/Cloudflare-DDNS/master/cloudflare-ddns.sh >> /** PATH TO FILE **/cloudflare-ddns/cloudflare-ddns.sh
    `


2. Change directory and enable execution permissions
    `
    chmod +x /** PATH TO FILE **/cloudflare-ddns.sh
    `


3.  In the client file, input your Cloudflare account email, API key, and Zone ID in the *Global Variables* section

    ```bash
    # Global Variables
    cf_api_token= # Insert API token here
    zone_id= # Insert zone ID here
    ip_record_loc="/tmp/ip-record" # Location of ip records file
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    dns_entries_loc="$script_dir/dns-entries" # Location of dns entries file (default: next to this script)
    ```

    * The zone ID can be found on your Cloudflare dashboard, and your API key can be found in your profile.
    * By default the `dns-entries` file lives in the same directory as the script.  You may also wish to change the location of your dns entries and IP records files: you can do so here.


4.  Get your A-record ID's
    * Use your zone ID, Cloudflare account email, and account API key
    `
    curl -X GET "https://api.cloudflare.com/client/v4/zones/** ZONE ID **/dns_records?type=A" -H "Authorization: Bearer ** API Token **" -H "Content-Type: application/json"
    `


5.  Create a new file called `dns-entries` in the same directory as the script and place each entry on a new line.  
    * In each entry, list the A-Record Name, A-Record ID, TTL, and Proxied, each separated by a single space.

    Eg.
    > A-record-name A-record-ID TTL Proxied
    > ```
    > www abcdefghijklmnopqrstuvwxyz 300 true
    > root 1234567890abcdefghijklmnop 180 false
	> ```

6.  Set up the client to run automatically with cron.
    `
    crontab -e
    `

    Eg. Set the client to check for IP updates every 5 minutes
    > `*/5 * * * * /** PATH TO FILE **/cloudflare-ddns/cloudflare-ddns.sh`

7.  You're done!  To test if your client is working, delete the IP records file and change your records to something random in the Cloudflare dashboard.  When the client is next run, your records will be matched with your current IP.

## Multiple Domains

Use `cloudflare-multi-ddns.sh`.  Rather than having the authentication email, API key, and zone id specified by the script, they are stored in the `dns-entries` file.
Your `dns-entries` file will look like this:
    * In each entry, list the api_token, zone_id, A-Record Name, A-Record ID, TTL, and Proxied, each separated by a single space.

Eg.
> Api_key Zone_id A-record-name A-record-ID TTL Proxied
> ```
> cf_api_key_here zone_id_here www a_record_id_here 300 true
> different_cf_api_key_here different_zone_id_here @ a_record_id_here 180 false
> ```

## Managing entries interactively

Instead of looking up record IDs by hand (steps 4 and 5), you can use `update-dns-entries.sh` to pick records from a list.  It requires `curl` and `jq`.

```bash
./update-dns-entries.sh -t API_TOKEN -z ZONE_ID [-z ZONE_ID ...] [-f FILE] [-s]
```

* `-f` sets the `dns-entries` file to update.  It defaults to `dns-entries` in the same directory as the script, the same place the DDNS scripts look.

* The script fetches every A record in the given zone(s) and lists them, marking the ones already in `dns-entries` as *monitored* and the rest as *new*.
* Use the arrow keys (or `j`/`k`) to move, `Space` to select or deselect, `a` to select or deselect all, and `Enter` to continue (`q` quits without changes).
* Selected records are added to `dns-entries` and deselected monitored records are removed.  You are asked to confirm before anything is written, and the previous file is saved as `dns-entries.bak`.
* Entries in `dns-entries` whose record no longer exists in Cloudflare are flagged in red as *missing in Cloudflare*.  They stay selected (kept) unless you deselect them; press `d` to deselect all of them at once.
* Pass `-z` several times (or comma-separate IDs) to work with multiple zones.  Entries are written in the `cloudflare-multi-ddns.sh` format by default; use `-s` for the single-zone `cloudflare-ddns.sh` format.  An existing file's format is detected automatically.

## Notes
* Do not share your API token(s).  Anyone who has it can make changes to your account.
