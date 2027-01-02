# Contributing

Deutsch: [CONTRIBUTING.de.md](CONTRIBUTING.de.md)

## Bugs and ideas

Both are welcome. Open an issue with the [bug form or the idea form](https://github.com/brummilab/Sweepr/issues/new/choose) and write in English or German. Issues are public, so remove user names, computer names and company names from paths and output first.

## Code

Sweepr does not accept code from others at the moment, so please do not send pull requests. If you would like something changed, describe it in an issue; that helps.

## Security

Please do not report a vulnerability in a public issue. Report it privately as described in [SECURITY.md](SECURITY.md).

## Build and check it yourself

You need Git and Go 1.26 or newer. The PowerShell scripts run with Windows PowerShell 5.1 on Windows 10 or 11; their tests use Pester 5 or newer, which the test scripts install for your user when it is missing.

On Windows, in the folder of a clone:

```powershell
.\scripts\test.ps1              # Pester and Go tests
.\scripts\build.ps1             # builds bin\analyze.exe and bin\status.exe
.\sweepr.ps1 clean --dry-run    # preview from the source, removes nothing
```

If Windows does not allow running scripts, start them like this: `powershell -ExecutionPolicy Bypass -File .\scripts\test.ps1`.

On Linux the Go code and a part of the PowerShell tests can be checked:

```bash
gofmt -l cmd                    # prints nothing when the code is formatted
go test ./cmd/...
GOOS=windows go build ./cmd/...
./scripts/gate.sh               # gofmt, go vet, Go tests, Windows build, PowerShell syntax and Pester
```

`gate.sh` needs PowerShell 7 (`pwsh`, or set `PWSH` to its path). Tests that need Windows fail there; the script accepts only the ones listed in `tests/linux-known-failures.txt`.

Rules for changes to the code are in [docs/engineering-rules.md](docs/engineering-rules.md).

## License

GPL-3.0, see [LICENSE](LICENSE).
