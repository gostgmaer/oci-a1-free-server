# Oracle A1 free server: GitHub Actions retry

Every 10 minutes from 4:15 to 6:00 AM IST, GitHub tries once to create a free Oracle Cloud server:
VM.Standard.A1.Flex, 2 OCPU / 12 GB, Ubuntu 24.04 (Arm), India West (Mumbai), SSH only.
When it succeeds, it emails you the server's details (name, shape, region, public IP, ssh command)
and the schedule turns itself off. If the email can't be sent, it stays on and tries the email again.

Files:
- `.github/workflows/oci-a1-retry.yml`: the schedule
- `scripts/a1-launch.sh`: one launch attempt with the free-tier checks
- `scripts/send-details.py`: emails the server details through Gmail

## Free minutes

This repo is public, so GitHub's standard runners cost nothing here.
It runs every 10 minutes from 4:15 to 6:00 AM IST (22:45 to 00:30 UTC), 11 runs a night, and each run takes about 1 minute.
You can also press Run workflow at any time.
GitHub may pause scheduled runs in a public repo after 60 days with no commits; press Run workflow to wake it.
In a private repo, use every 2 hours (`"41 */2 * * *"`) to stay inside GitHub Free's included minutes.

Secrets are encrypted and hidden in logs, and the script never prints your IDs, keys or the server's IP.

## 1. The repo

Already done: this repo holds the workflow, the script and this README.

## 2. Create an Oracle API key (in the console, no CLI needed)

1. Sign in to the Oracle console. Profile icon (top right) > My profile.
2. Under Resources, open Tokens and keys (API keys) > Add API key.
3. Choose Generate API key pair > Download private key (a `.pem` file) > Add.
4. Oracle shows a "Configuration file preview" with `user`, `fingerprint`, `tenancy` and `region`.
   Keep that window open for the next step.

Keep the `.pem` file private. Never paste it, or any code, into a chat.

## 3. Add the repository secrets

In the repo: Settings > Secrets and variables > Actions > New repository secret. Add six:

| Name | Value |
|---|---|
| `OCI_USER_OCID` | `user=` value from the preview (starts `ocid1.user.`) |
| `OCI_TENANCY_OCID` | `tenancy=` value (starts `ocid1.tenancy.`) |
| `OCI_FINGERPRINT` | `fingerprint=` value (like `12:ab:...`) |
| `OCI_REGION` | `ap-mumbai-1` |
| `OCI_PRIVATE_KEY` | Open the downloaded `.pem` in Notepad and paste ALL of it, including the BEGIN and END lines |
| `SSH_PUBLIC_KEY` | The one line from `C:\Users\<you>\.ssh\id_rsa.pub` (starts `ssh-rsa`) |

## 3b. Add the email secrets (Gmail app password)

The email is sent from your own Gmail with an app password, which works only for sending mail
and can be removed at any time. Your normal Gmail password is never used.

1. Gmail needs 2-Step Verification on: Google Account > Security > 2-Step Verification.
2. Go to https://myaccount.google.com/apppasswords, name it `oci-a1`, press Create,
   and copy the 16-letter password Google shows (only shown once).
3. Add three more repository secrets the same way as above:

| Name | Value |
|---|---|
| `SMTP_USERNAME` | Your Gmail address |
| `SMTP_PASSWORD` | The 16-letter app password, without spaces |
| `NOTIFY_EMAIL` | The address to send the details to (can be the same Gmail) |

Secrets stay hidden even though this repo is public. Once the server exists, the run summary
shows its details, public IP included, so anyone who opens this repo's Actions can see that IP.

## 4. Start it and check the logs

1. Actions tab. If asked, click "I understand my workflows, go ahead and enable them".
2. Click "Oracle A1 free server retry" > Run workflow > Run workflow, to test once now.
3. Click the run > `launch` > open "Try to create the A1 server" to read the log.
   The run page also shows a one-line summary at the bottom.
   - "Oracle is out of A1 capacity right now": normal, it tries again in 10 minutes, or the next morning.
   - A red X: open the step; a wrong secret shows up here. GitHub also emails you about failed runs.
4. Then just leave it. GitHub may run schedules a few minutes late at busy times.

## 5. When it succeeds

- The run summary shows all the details (name, shape, region, image, public and private IP, ssh command).
- You get an email "Your free Oracle A1 server is ready" with the same details.
- The workflow then switches itself off (Actions shows it as disabled).
- If the email secrets are missing or wrong, the "Email the server details" step goes red and the
  workflow stays on; fix the secrets and the next run sends the email, then switches off.
- The public IP is also in the Oracle console: Compute > Instances > `a1-free-ubuntu` > Public IP address.
- Connect from Windows PowerShell:

```powershell
ssh -i $HOME\.ssh\id_rsa ubuntu@<public-ip>
```

Then on the server: `sudo apt update && sudo apt upgrade -y`

## Notes

- Free-tier guards: the script refuses to run if A1 use would go past 2 OCPU / 12 GB or storage past 200 GB,
  and it never creates a second A1 server. Nothing it creates is a paid resource.
- It creates its own network once (`a1-vcn`, public subnet, internet gateway). Only SSH (22) and ping are open.
  Ports 80/443 can be added later.
- Oracle can reclaim Always Free servers that stay almost idle for 7 days, so keep something running on it.
- After the server exists, you can delete the API key in My profile > Tokens and keys and the repo secrets.
