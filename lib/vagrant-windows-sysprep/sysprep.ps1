param(
    [string]$ComputerName = $null,
    [string]$Username = 'vagrant',
    [string]$Password = 'vagrant'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
trap {
    Write-Output "ERROR: $_"
    Write-Output (($_.ScriptStackTrace -split '\r?\n') -replace '^(.*)$','ERROR: $1')
    Write-Output (($_.Exception.ToString() -split '\r?\n') -replace '^(.*)$','ERROR EXCEPTION: $1')
    Exit 1
}

if (!$ComputerName) {
    $ComputerName = $env:COMPUTERNAME
}

$unattendPath = "$PSScriptRoot\vagrant-windows-sysprep-unattend.xml"
$unattendPs1Path = "$PSScriptRoot\vagrant-windows-sysprep-unattend.ps1"

# sysprep renames the user that has the well-known Administrator SID
# to the Administrator name, when $Username has that SID, we must
# rename Administrator back to the $Username name.
# NB this SID always has the format S-1-5-21-<domain>-500.
# see https://support.microsoft.com/en-us/help/243330/well-known-security-identifiers-in-windows-operating-systems
$administratorLocalUser = Get-LocalUser | Where-Object {$_.SID.Value -match '^S-1-5-21-.+-500$'}
$enableAdministrator = $administratorLocalUser.Enabled
$renameAdministratorToUsername = $administratorLocalUser.Name -eq $Username

# NB doing an auto-logon after a sysprep has two effects:
#    1. make Windows 10 1809 not ask for an account creation (regardless of the
#       value of SkipUserOOBE/SkipMachineOOBE).
#       NB even when you disable the local accounts security questions with:
#               # Windows 10 1803 started to require local account security questions but provided
#               # no way to configure or skip those on sysprep, so we have to manually disable
#               # that feature.
#               # NB even with this windows stills asks for a Password Hint.
#               # see https://docs.microsoft.com/en-us/windows-hardware/customize/desktop/customize-oobe
#               Write-Host 'Disabling the use of Security Questions for Local Accounts...'
#               Set-ItemProperty `
#                   -Path HKLM:\SOFTWARE\Policies\Microsoft\Windows\System `
#                   -Name NoLocalPasswordResetQuestions `
#                   -Value 1
#          Windows will still ask for a password hint...
#    2. make vagrant be able to go through the stage (on Windows 10 1809):
#           ==> default: Mounting SMB shared folders...
#               default: /home/rgl/Projects/windows-2016-vagrant/example => /vagrant
# NB there's a bug somewhere in windows sysprep machinery that prevents it from setting the
#    ComputerName when the name doesn't really change (like when you use config.vm.hostname),
#    it will instead set the ComputerName to something like WIN-0F47SUATAF5.
#    so this configuration will not really work... but its here to see when they fix this problem.
Write-Host 'Configuring sysprep...'
Set-Content `
    -Encoding UTF8 `
    -Path $unattendPath `
    -Value (
        (Get-Content -Raw $unattendPath) `
            -replace '@@COMPUTERNAME@@',$ComputerName `
            -replace '@@USERNAME@@',$Username `
            -replace '@@PASSWORD@@',$Password `
            -replace '@@UNATTENDPS1PATH@@',$unattendPs1Path
    )
$unattendPs1 = @'
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
trap {
    Write-Host "ERROR: $_"
    Write-Host (($_.ScriptStackTrace -split '\r?\n') -replace '^(.*)$','ERROR: $1')
    Write-Host (($_.Exception.ToString() -split '\r?\n') -replace '^(.*)$','ERROR EXCEPTION: $1')
    Write-Host
    Write-Host 'Sleeping during 60 minutes to give you time to see this error message...'
    Start-Sleep -Seconds (60*60)
    Exit 1
}

$Host.UI.RawUI.WindowTitle = 'WARNING :: vagrant-windows-sysprep :: do NOT touch anything :: WARNING'

Write-Host @"
WARNING WARNING WARNING WARNING WARNING WARNING

  this is being run by vagrant-windows-sysprep

            do NOT touch anything

WARNING WARNING WARNING WARNING WARNING WARNING

"@

if ($enableAdministrator) {
    Get-LocalUser -Name Administrator | Enable-LocalUser
} else {
    Get-LocalUser -Name Administrator | Disable-LocalUser
}

if ($renameAdministratorToUsername) {
    Get-LocalUser -Name Administrator | Rename-LocalUser -NewName $Username
}

# disable auto logon.
# see https://learn.microsoft.com/en-us/windows/win32/secauthn/msgina-dll-features
# see http://www.pinvoke.net/default.aspx/advapi32.lsaretrieveprivatedata
# see https://attack.mitre.org/techniques/T1003/004/
Write-Host 'Disabling auto logon...'
Add-Type @"
using System;
using System.Runtime.InteropServices;
using System.Text;

namespace PInvoke
{
    public class LSAUtil
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct LSA_UNICODE_STRING
        {
            public UInt16 Length;
            public UInt16 MaximumLength;
            public IntPtr Buffer;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct LSA_OBJECT_ATTRIBUTES
        {
            public int Length;
            public IntPtr RootDirectory;
            public LSA_UNICODE_STRING ObjectName;
            public uint Attributes;
            public IntPtr SecurityDescriptor;
            public IntPtr SecurityQualityOfService;
        }

        private enum LSA_AccessPolicy : long
        {
            POLICY_VIEW_LOCAL_INFORMATION = 0x00000001L,
            POLICY_VIEW_AUDIT_INFORMATION = 0x00000002L,
            POLICY_GET_PRIVATE_INFORMATION = 0x00000004L,
            POLICY_TRUST_ADMIN = 0x00000008L,
            POLICY_CREATE_ACCOUNT = 0x00000010L,
            POLICY_CREATE_SECRET = 0x00000020L,
            POLICY_CREATE_PRIVILEGE = 0x00000040L,
            POLICY_SET_DEFAULT_QUOTA_LIMITS = 0x00000080L,
            POLICY_SET_AUDIT_REQUIREMENTS = 0x00000100L,
            POLICY_AUDIT_LOG_ADMIN = 0x00000200L,
            POLICY_SERVER_ADMIN = 0x00000400L,
            POLICY_LOOKUP_NAMES = 0x00000800L,
            POLICY_NOTIFICATION = 0x00001000L
        }

        [DllImport("advapi32.dll", SetLastError = true, PreserveSig = true)]
        private static extern uint LsaRetrievePrivateData(
            IntPtr PolicyHandle,
            ref LSA_UNICODE_STRING KeyName,
            out IntPtr PrivateData
        );

        [DllImport("advapi32.dll", SetLastError = true, PreserveSig = true)]
        private static extern uint LsaStorePrivateData(
            IntPtr policyHandle,
            ref LSA_UNICODE_STRING KeyName,
            ref LSA_UNICODE_STRING PrivateData
        );

        [DllImport("advapi32.dll", SetLastError = true, PreserveSig = true)]
        private static extern uint LsaOpenPolicy(
            ref LSA_UNICODE_STRING SystemName,
            ref LSA_OBJECT_ATTRIBUTES ObjectAttributes,
            uint DesiredAccess,
            out IntPtr PolicyHandle
        );

        [DllImport("advapi32.dll", SetLastError = true, PreserveSig = true)]
        private static extern uint LsaNtStatusToWinError(
            uint status
        );

        [DllImport("advapi32.dll", SetLastError = true, PreserveSig = true)]
        private static extern uint LsaClose(
            IntPtr policyHandle
        );

        [DllImport("advapi32.dll", SetLastError = true, PreserveSig = true)]
        private static extern uint LsaFreeMemory(
            IntPtr buffer
        );

        private LSA_OBJECT_ATTRIBUTES objectAttributes;
        private LSA_UNICODE_STRING localsystem;
        private LSA_UNICODE_STRING secretName;

        public LSAUtil(string key)
        {
            if (key.Length == 0)
            {
                throw new Exception("Key length zero");
            }
            objectAttributes = new LSA_OBJECT_ATTRIBUTES();
            objectAttributes.Length = 0;
            objectAttributes.RootDirectory = IntPtr.Zero;
            objectAttributes.Attributes = 0;
            objectAttributes.SecurityDescriptor = IntPtr.Zero;
            objectAttributes.SecurityQualityOfService = IntPtr.Zero;
            localsystem = new LSA_UNICODE_STRING();
            localsystem.Buffer = IntPtr.Zero;
            localsystem.Length = 0;
            localsystem.MaximumLength = 0;
            secretName = new LSA_UNICODE_STRING();
            secretName.Buffer = Marshal.StringToHGlobalUni(key);
            secretName.Length = (UInt16)(key.Length * UnicodeEncoding.CharSize);
            secretName.MaximumLength = (UInt16)((key.Length + 1) * UnicodeEncoding.CharSize);
        }

        private IntPtr GetLsaPolicy(LSA_AccessPolicy access)
        {
            IntPtr LsaPolicyHandle;
            uint ntsResult = LsaOpenPolicy(ref this.localsystem, ref this.objectAttributes, (uint)access, out LsaPolicyHandle);
            uint winErrorCode = LsaNtStatusToWinError(ntsResult);
            if (winErrorCode != 0)
            {
                throw new Exception("LsaOpenPolicy failed: " + winErrorCode);
            }
            return LsaPolicyHandle;
        }

        private static void ReleaseLsaPolicy(IntPtr LsaPolicyHandle)
        {
            uint ntsResult = LsaClose(LsaPolicyHandle);
            uint winErrorCode = LsaNtStatusToWinError(ntsResult);
            if (winErrorCode != 0)
            {
                throw new Exception("LsaClose failed: " + winErrorCode);
            }
        }

        private static void FreeMemory(IntPtr Buffer)
        {
            uint ntsResult = LsaFreeMemory(Buffer);
            uint winErrorCode = LsaNtStatusToWinError(ntsResult);
            if (winErrorCode != 0)
            {
                throw new Exception("LsaFreeMemory failed: " + winErrorCode);
            }
        }

        public void SetSecret(string value)
        {
            LSA_UNICODE_STRING lusSecretData = new LSA_UNICODE_STRING();
            if (value.Length > 0)
            {
                // Create data and key.
                lusSecretData.Buffer = Marshal.StringToHGlobalUni(value);
                lusSecretData.Length = (UInt16)(value.Length * UnicodeEncoding.CharSize);
                lusSecretData.MaximumLength = (UInt16)((value.Length + 1) * UnicodeEncoding.CharSize);
            }
            else
            {
                // Delete data and key.
                lusSecretData.Buffer = IntPtr.Zero;
                lusSecretData.Length = 0;
                lusSecretData.MaximumLength = 0;
            }
            IntPtr LsaPolicyHandle = GetLsaPolicy(LSA_AccessPolicy.POLICY_CREATE_SECRET);
            uint result = LsaStorePrivateData(LsaPolicyHandle, ref secretName, ref lusSecretData);
            ReleaseLsaPolicy(LsaPolicyHandle);
            uint winErrorCode = LsaNtStatusToWinError(result);
            if (winErrorCode != 0)
            {
                throw new Exception("LsaStorePrivateData failed: " + winErrorCode);
            }
        }

        public string GetSecret()
        {
            IntPtr PrivateData = IntPtr.Zero;
            IntPtr LsaPolicyHandle = GetLsaPolicy(LSA_AccessPolicy.POLICY_GET_PRIVATE_INFORMATION);
            uint ntsResult = LsaRetrievePrivateData(LsaPolicyHandle, ref secretName, out PrivateData);
            ReleaseLsaPolicy(LsaPolicyHandle);
            uint winErrorCode = LsaNtStatusToWinError(ntsResult);
            if (winErrorCode != 0)
            {
                throw new Exception("LsaRetrievePrivateData failed: " + winErrorCode);
            }
            LSA_UNICODE_STRING lusSecretData = (LSA_UNICODE_STRING)Marshal.PtrToStructure(PrivateData, typeof(LSA_UNICODE_STRING));
            string value = Marshal.PtrToStringAuto(lusSecretData.Buffer).Substring(0, lusSecretData.Length / 2);
            FreeMemory(PrivateData);
            return value;
        }
    }
}
"@
$autoLogonKeyPath = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
Set-ItemProperty `
    -Path $autoLogonKeyPath `
    -Name AutoAdminLogon `
    -Value 0
Remove-ItemProperty `
    -Path $autoLogonKeyPath `
    -Name @(
        ,'AutoLogonCount'
        ,'AutoLogonSID'
        ,'DefaultDomainName'
        ,'DefaultUserName'
        ,'DefaultPassword'
    ) `
    -ErrorAction SilentlyContinue

# enable the remote access services.
@(
    'WinRM'
    'sshd'
) | ForEach-Object {
    $service = Get-Service -Name $_ -ErrorAction SilentlyContinue
    if ($service) {
        Write-Host "Enabling the $_ service..."
        $result = sc.exe config $_ start= delayed-auto
        if ($result -ne '[SC] ChangeServiceConfig SUCCESS') {
            throw "sc.exe config $_ failed with $result"
        }
        Write-Host "Starting the $_ service..."
        Start-Service -Name $_
    }
}

Write-Host 'Logging off...'
logoff
'@ `
    -replace '\$enableAdministrator',"$(if ($enableAdministrator) {'$true'} else {'$false'})" `
    -replace '\$renameAdministratorToUsername',"$(if ($renameAdministratorToUsername) {'$true'} else {'$false'})" `
    -replace '\$Username',"'$Username'"
Set-Content `
    -Encoding UTF8 `
    -Path $unattendPs1Path `
    -Value $unattendPs1

Write-Host 'Syspreping...'
$sysprepSucceededTagPath = 'C:\Windows\System32\Sysprep\Sysprep_succeeded.tag'
# NB although sysprep is supposed to delete this, to be safe (e.g. earlier
#    sysprep errors), delete it.
if (Test-Path $sysprepSucceededTagPath) {
    Remove-Item -Force $sysprepSucceededTagPath
}
C:/Windows/System32/Sysprep/sysprep.exe `
    /mode:vm `
    /generalize `
    /oobe `
    /quiet `
    /quit `
    "/unattend:$unattendPath" `
    | Out-String -Stream

Write-Host 'Checking for sysprep errors...'
if (!(Test-Path $sysprepSucceededTagPath)) {
    Get-Content C:\Windows\System32\Sysprep\Panther\setuperr.log
    throw "sysprep failed because no $sysprepSucceededTagPath file was found. for more details see the C:\Windows\System32\Sysprep\Panther\setupact.log file (and related files)."
}

Write-Host 'Ensuring the windows image state is IMAGE_STATE_GENERALIZE_RESEAL_TO_OOBE...'
$imageState = (Get-ItemProperty HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup\State).ImageState
if ($imageState -ne 'IMAGE_STATE_GENERALIZE_RESEAL_TO_OOBE') {
    throw "the windows image state $imageState is not the expected IMAGE_STATE_GENERALIZE_RESEAL_TO_OOBE."
}

# disable the remote access services.
# NB they will be enabled by $unattendPs1 script (created above) after the oobe
#    phase is complete.
@(
    'WinRM'
    'sshd'
) | ForEach-Object {
    $service = Get-Service -Name $_ -ErrorAction SilentlyContinue
    if ($service) {
        Write-Host "Disabling the $_ service..."
        Set-Service -Name $_ -StartupType Disabled
    }
}

Write-Host 'Stopping computer...'
Stop-Computer -Force
