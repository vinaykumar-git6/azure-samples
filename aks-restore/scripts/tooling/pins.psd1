# Single source of truth for everything the pipelines download. Every artifact is verified against its
# SHA-256 before use (scripts/tooling/Tooling.psm1). When bumping a version, take the digest from the
# publisher (extension index sha256Digest, dl.k8s.io *.sha256, GitHub release *.sha256) AND recompute it
# locally from the downloaded file before committing - see README "Updating pinned tools".
@{
    Platform            = 'linux-amd64'

    # Oldest Azure CLI the pinned dataprotection extension supports (azext.minCliCoreVersion).
    AzureCliMinVersion  = '2.75.0'

    AzCliExtensions     = @(
        @{
            Name    = 'dataprotection'
            Version = '1.14.1'
            Url     = 'https://azcliprod.blob.core.windows.net/cli-extensions/dataprotection-1.14.1-py3-none-any.whl'
            Sha256  = 'e9c5d5bbcd072f164bb267adfa9e619604fb68125566a06494ec76eac5da501b'
        }
    )

    # Only needed when kubernetes.enabled is true (cleanup, ownership labels, verification).
    Tools               = @(
        @{
            Name         = 'kubectl'
            Version      = 'v1.38.0'
            Url          = 'https://dl.k8s.io/release/v1.38.0/bin/linux/amd64/kubectl'
            Sha256       = '1926169e7cc6b4db41157ea544fb523ef2bf610602d2685839e5628fea9c6cdd'
            ArchiveEntry = ''
        }
        @{
            Name         = 'kubelogin'
            Version      = 'v0.2.22'
            Url          = 'https://github.com/Azure/kubelogin/releases/download/v0.2.22/kubelogin-linux-amd64.zip'
            Sha256       = '716cbcb1880bca8f0e976b8917d06fcfe04de2c1e737eaaabbb26e2782330119'
            ArchiveEntry = 'bin/linux_amd64/kubelogin'
        }
    )

    # CI-only modules missing from the Microsoft-hosted image. ContentSha256 = Get-DirectoryContentDigest of the
    # module folder, so it does not depend on how the package was downloaded.
    PowerShellModules   = @(
        @{
            Name          = 'powershell-yaml'
            Version       = '0.4.12'
            ContentSha256 = 'a665c1d45e0cb35afcdf89587104de18225f60787ee11f514a6e381ece472afd'
        }
    )

    # Preinstalled on the Microsoft-hosted ubuntu-24.04 image (nothing downloaded); minimum versions enforced.
    PreinstalledModules = @(
        @{ Name = 'Pester'; MinimumVersion = '5.5.0' }
        @{ Name = 'PSScriptAnalyzer'; MinimumVersion = '1.21.0' }
    )
}
