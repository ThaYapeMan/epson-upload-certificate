# Epson Printer/Scanner TLS Certificate Upload Tool

A Python script to automate the upload of TLS certificates to Epson network printers and scanners via their web interface.

## Description

This tool automates the process of uploading TLS certificates to Epson printers or scanners that support HTTPS administration. It handles authentication, certificate splitting (Epson devices require certificate chains to be split into individual certificates), and validation of the upload process.

> [!NOTE]
>
> This tool works by automating the printer's web interface. If Epson changes the web interface structure in future firmware updates, the script may need to be updated accordingly.

## About this fork

This is a fork of [franzs/epson-upload-certificate](https://github.com/franzs/epson-upload-certificate) with the changes that were needed to make it work on an Epson **WorkForce Pro WF-C5890 Series**, plus a deploy hook for automatic renewal with [acme.sh](https://github.com/acmesh-official/acme.sh).

Changes compared to the original:

- **Extra login field.** The login now sends the hidden form field `SEL_SESSIONTYPE=ADMIN`. Without it the WF-C5890 answers `404 Not Found` on `PRESENTATION/ADVANCED/PASSWORD/SET`.
- **Web Config in another language.** The original treats a missing English confirmation message ("Shutting down", "Setup complete") as a failed upload. A device whose Web Config is set to another language answers in that language, so the upload succeeded but was reported as failed. A missing message is now a note on stderr. See [Verifying the result](#verifying-the-result).
- **`--insecure` option.** Keeps TLS verification of the device switched off, also when a CA-signed certificate is already active. Needed once for a device that presents an incomplete certificate chain (for example after importing a certificate by hand without the intermediate).
- **Administrator name is optional.** `EPSON_CERT_UPLOAD_USERNAME` may be empty or unset, for devices that are logged in to with the password alone. Tested against a simulated device only; on the WF-C5890 an administrator name was set.
- **`contrib/acme.sh/`**: a deploy hook that uploads a renewed certificate and then verifies what the device presents.

## Credit

The idea and the original Python script come from [Fazal Majid](https://blog.majid.info/). He did all the hard initial work and published it here:
[Automating Epson SSL/TLS certificate renewal](https://blog.majid.info/epson-certificates/)

## Features

- Automated certificate upload via Epson's web interface
- Supports certificate chains (up to 3 certificates)
- Secure credential handling via environment variables
- Configurable request timeout
- Comprehensive error handling and validation
- PEM/DER format support

## Requirements

- Python 3.6 or higher
- `requests` library
- `html5lib` library

## Installation

Clone this repository:

```bash
git clone https://github.com/franzs/epson-upload-certificate.git
cd epson-upload-certificate
```

Install required dependencies:

```bash
pip install requests html5lib
```

Or using `requirements.txt`:

```bash
pip install -r requirements.txt
```

## Usage

### Example Usage

```bash
export EPSON_CERT_UPLOAD_USERNAME="admin"
export EPSON_CERT_UPLOAD_PASSWORD="your_password"

./epson_upload_certificate.py \
  --url https://printer.example.com \
  --cert /path/to/certificate.pem \
  --key /path/to/private-key.pem
```

> [!WARNING]
>
> After uploading a certificate to the device, communication with the device will be interrupted for a few seconds while it applies the new certificate.

### Command Line Options

- `--url`: Base URL of the Epson printer/scanner (required)
- `--cert`: Path to the certificate file (required)
- `--key`: Path to the private key file (required)
- `--timeout`: Request timeout in seconds (default: 30)
- `--insecure`: Never verify the TLS certificate of the device, also when a CA-signed certificate is active

### Environment Variables

- `EPSON_CERT_UPLOAD_PASSWORD`: Admin password for the printer/scanner (required)
- `EPSON_CERT_UPLOAD_USERNAME`: Admin username for the printer/scanner. May be empty or unset if the device has no administrator name

## Certificate Requirements

- **Format**: PEM or DER format
- **Certificate Chain**: Maximum of 3 certificates
- **Private Key**: Must match the certificate
- **Bundled Certificates**: Supported (automatically split)

> [!NOTE]
>
> Let's Encrypt certificates work fine. Use `fullchain.pem` with `--cert` and `privkey.pem` with `--key`.

## Verifying the result

The script reports success when the device accepted the upload request. Whether the device really switched to the new certificate is best checked from the outside, by comparing serial numbers a minute after the upload:

```bash
openssl x509 -in /path/to/certificate.pem -noout -serial -enddate
echo | openssl s_client -connect printer.example.com:443 -servername printer.example.com 2>/dev/null \
  | openssl x509 -noout -serial -enddate
```

Both commands must print the same serial number. This check works in every Web Config language, which the confirmation message does not.

## Automatic renewal with acme.sh

`contrib/acme.sh/epson-deploy.sh` is a deploy hook that uploads the certificate after every renewal, waits for the device to restart its network service, and compares the serial number the device presents with the one in the certificate file. On success it writes one line to a log; on failure it prints the reason, exits with code 1 and, if configured, sends one mail.

The hook waits until the device answers before it uploads, and tries a failed upload a second time, because the device is unreachable for a while each time it restarts its network service. If the device already presents the certificate, nothing is uploaded (set `EPSON_FORCE_UPLOAD=1` to upload anyway).

1. Give the device a DNS name that points at the device itself, for example `printer.example.com`, and issue a certificate for it with a DNS challenge. An RSA key is the safe choice:

   ```bash
   acme.sh --issue --dns dns_cf -d printer.example.com --keylength 2048 --server letsencrypt
   ```

2. Install this repository and the hook:

   ```bash
   git clone https://github.com/ThaYapeMan/epson-upload-certificate.git /opt/epson-upload-certificate
   install -m 700 /opt/epson-upload-certificate/contrib/acme.sh/epson-deploy.sh /opt/scripts/epson-deploy.sh
   install -m 600 /opt/epson-upload-certificate/contrib/acme.sh/epson-cert.env.example /root/.epson-cert.env
   ```

3. Edit `/root/.epson-cert.env`: the administrator name and password of the device, `EPSON_HOST`, and optionally a mail address for failures.

4. Run the hook once by hand, then register it with acme.sh so that it runs after every renewal:

   ```bash
   /opt/scripts/epson-deploy.sh
   acme.sh --install-cert -d printer.example.com --reloadcmd "/opt/scripts/epson-deploy.sh"
   ```

5. Test the whole chain with a forced renewal:

   ```bash
   acme.sh --renew -d printer.example.com --force
   ```

> [!NOTE]
>
> If the device presents an incomplete chain (verification errors such as "unable to get local issuer certificate"), set `EPSON_UPLOAD_ARGS='--insecure'` in the settings file for the first run. The upload sends the full chain, after which verification works and the setting can be removed.

## Troubleshooting

### "404 Client Error: Not Found" on `PRESENTATION/ADVANCED/PASSWORD/SET`

- The device expects a login field the script does not send. This fork sends `SEL_SESSIONTYPE=ADMIN`; if a 404 still appears, compare the fields of the login form at `PRESENTATION/ADVANCED/PASSWORD/TOP` with the ones in `authenticate()`

### "Setup token not found in form" directly after the login

- Most often a wrong administrator name or password. The device answers a failed login with status 200 and an error text in its own language, so the login step itself does not fail; the next page then comes without its form. Check the credentials in a browser first
- Several failed logins in a row can make the device refuse connections for a while

### The script reports success but the device still shows the old certificate

- See [Verifying the result](#verifying-the-result)

### "Authentication failed with status code 401"

- Verify your username and password are correct
- Ensure the device's web interface is accessible

### "Setup token not found in form"

- The device's web interface may have changed
- Check if your device model is supported

### "Too many certificates found"

- Epson devices support a maximum of 3 certificates in the chain
- Remove intermediate certificates if possible

### Connection timeout

- Increase the timeout with `--timeout 60`
- Check network connectivity to the device

### "No certificates found in file"

- Verify the certificate file is in PEM format
- Ensure the file contains `BEGIN CERTIFICATE` and `END CERTIFICATE` markers

## Tested Devices

This script has been tested with the following Epson devices:

- EcoTank ET-16600
- WorkForce DS-730N
- WorkForce Pro WF-C5890 Series (Web Config in Dutch; this fork)

If you successfully use this with other Epson models, please open an issue or PR to add it to the list!

## License

This project is licensed under the GNU General Public License v3.0 - see the [LICENSE](LICENSE) file for details.

## Disclaimer

This is an unofficial tool and is not affiliated with or endorsed by Epson. Use at your own risk. Always backup your printer configuration before making changes.
