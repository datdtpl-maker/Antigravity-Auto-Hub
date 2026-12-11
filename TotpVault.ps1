# Pure 7-bit ASCII TOTP (RFC 6238) Authenticator & DPAPI Encrypted Vault for Antigravity Hub
function ConvertFrom-Base32String {
    param([string]$InputText)
    if (-not $InputText) { return $null }
    $s = $InputText.Trim()
    if ($s -match '(?i)[?&]secret=([A-Z2-7=%]+)') {
        $s = [uri]::UnescapeDataString($Matches[1])
    }
    $clean = ($s -replace '[\s\-=]', '').ToUpperInvariant()
    if (-not $clean -or $clean -notmatch '^[A-Z2-7]+$') { return $null }
    $alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567'
    $bytes = [Collections.Generic.List[byte]]::new()
    $buffer = 0
    $bitsLeft = 0
    foreach ($ch in $clean.ToCharArray()) {
        $val = $alphabet.IndexOf($ch)
        if ($val -lt 0) { return $null }
        $buffer = ($buffer -shl 5) -bor $val
        $bitsLeft += 5
        if ($bitsLeft -ge 8) {
            $bitsLeft -= 8
            $bytes.Add([byte](($buffer -shr $bitsLeft) -band 0xFF))
        }
    }
    if ($bytes.Count -lt 1) { return $null }
    return $bytes.ToArray()
}

function Get-TotpCode {
    param(
        [string]$Secret,
        [int]$Digits = 6,
        [int]$Period = 30,
        [Nullable[long]]$UnixTime = $null
    )
    $key = ConvertFrom-Base32String $Secret
    if (-not $key) { return $null }
    $nowUnix = if ($null -ne $UnixTime) { [long]$UnixTime } else { [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() }
    $counter = [long][Math]::Floor($nowUnix / $Period)
    $remaining = $Period - ([int]($nowUnix % $Period))
    $counterBytes = [BitConverter]::GetBytes($counter)
    if ([BitConverter]::IsLittleEndian) { [Array]::Reverse($counterBytes) }
    $hmac = [Security.Cryptography.HMACSHA1]::new($key)
    try {
        $hash = $hmac.ComputeHash($counterBytes)
    } finally {
        $hmac.Dispose()
    }
    $offset = $hash[$hash.Length - 1] -band 0x0F
    $binary = (($hash[$offset] -band 0x7F) -shl 24) -bor
              (($hash[$offset + 1] -band 0xFF) -shl 16) -bor
              (($hash[$offset + 2] -band 0xFF) -shl 8) -bor
              ($hash[$offset + 3] -band 0xFF)
    $mod = [int][Math]::Pow(10, $Digits)
    $code = ($binary % $mod).ToString().PadLeft($Digits, '0')
    [pscustomobject]@{
        Code = $code
        Display = if ($Digits -eq 6) { "$($code.Substring(0,3)) $($code.Substring(3,3))" } else { $code }
        Remaining = $remaining
        Period = $Period
    }
}

function Get-TotpVaultPath {
    $root = if ($baseDir) { $baseDir } elseif ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
    return (Join-Path $root 'totp.local.clixml')
}

function Get-TotpVaultEntries {
    $path = Get-TotpVaultPath
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    try {
        $raw = Import-Clixml -LiteralPath $path -ErrorAction Stop
        $out = @()
        foreach ($item in @($raw)) {
            if ($item -is [pscredential] -and $item.UserName) {
                $sec = $item.GetNetworkCredential().Password
                if ($sec) { $out += [pscustomobject]@{ Name = $item.UserName; Secret = $sec } }
            }
        }
        return @($out | Sort-Object Name)
    } catch {
        return @()
    }
}

function Save-TotpVaultEntries {
    param([object[]]$Entries)
    $path = Get-TotpVaultPath
    $creds = @()
    foreach ($e in @($Entries)) {
        if (-not $e.Name -or -not $e.Secret) { continue }
        $sec = ConvertTo-SecureString ([string]$e.Secret) -AsPlainText -Force
        $creds += [pscredential]::new([string]$e.Name, $sec)
    }
    if ($creds.Count -eq 0) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
        return
    }
    $creds | Export-Clixml -LiteralPath $path -Force
}

function Set-TotpVaultEntry {
    param([string]$Name, [string]$Secret)
    $cleanName = ($Name -replace '[\x00-\x1f]', '').Trim()
    if (-not $cleanName) { throw 'InvalidName' }
    if (-not (ConvertFrom-Base32String $Secret)) { throw 'InvalidSecret' }
    $list = @(Get-TotpVaultEntries | Where-Object { $_.Name -ine $cleanName })
    $list += [pscustomobject]@{ Name = $cleanName; Secret = $Secret.Trim() }
    Save-TotpVaultEntries $list
}

function Remove-TotpVaultEntry {
    param([string]$Name)
    $list = @(Get-TotpVaultEntries | Where-Object { $_.Name -ine $Name })
    Save-TotpVaultEntries $list
}

function Show-HubTotpDialog {
    param($OwnerWindow)
    if ($script:HubTotpWindow -and $script:HubTotpWindow.IsLoaded) {
        $script:HubTotpWindow.Activate() | Out-Null
        return
    }
    $isDark = $false
    try { if ((Get-HubConfig).Theme -eq 'Amoled') { $isDark = $true } } catch { }
    $bgWin = if ($isDark) { '#0B0F14' } else { '#F4F7F9' }
    $bgCard = if ($isDark) { '#121821' } else { '#FFFFFF' }
    $fgMain = if ($isDark) { '#F1F5F9' } else { '#0F172A' }
    $fgMuted = if ($isDark) { '#94A3B8' } else { '#64748B' }
    $bdr = if ($isDark) { '#263041' } else { '#CBD5E1' }
    $accent = '#087F73'

    $lblTitle = "2FA Authenticator (TOTP) $([char]0x00B7) Antigravity Hub"
    $lblQuick = "L$([char]0x1EA5)y m$([char]0x00E3) nhanh (d$([char]0x00E1)n Secret Key Base32 ho$([char]0x1EB7)c link otpauth://)"
    $lblAccName = "T$([char]0x00EA)n t$([char]0x00E0)i kho$([char]0x1EA3)n (t$([char]0x00F9)y ch$([char]0x1ECD)n $([char]0x0111)$([char]0x1EC3) l$([char]0x01B0)u)"
    $lblSave = "L$([char]0x01B0)u 2FA"
    $lblCopy = "Copy m$([char]0x00E3)"
    $lblSaved = "KHO 2FA $([char]0x0110)$([char]0x00C3) L$([char]0x01AF)U (M$([char]0x00E3) h$([char]0x00F3)a DPAPI c$([char]0x1EE5)c b$([char]0x1ED9))"
    $lblPin = "Lu$([char]0x00F4)n n$([char]0x1ED5)i tr$([char]0x00EA)n c$([char]0x00F9)ng"
    $lblDel = "X$([char]0x00F3)a"

    $xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="2FA Authenticator" Width="470" Height="560" MinWidth="430" MinHeight="460"
        WindowStartupLocation="CenterOwner" Background="$bgWin" Topmost="True">
  <Grid Margin="16">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
    </Grid.RowDefinitions>

    <DockPanel Grid.Row="0" Margin="0,0,0,12">
      <CheckBox x:Name="ChkTopmost" Content="$lblPin" IsChecked="True" Foreground="$fgMuted" VerticalAlignment="Center" DockPanel.Dock="Right"/>
      <TextBlock Text="$lblTitle" FontSize="15" FontWeight="Bold" Foreground="$fgMain" VerticalAlignment="Center"/>
    </DockPanel>

    <Border Grid.Row="1" Background="$bgCard" BorderBrush="$bdr" BorderThickness="1" CornerRadius="10" Padding="14" Margin="0,0,0,12">
      <StackPanel>
        <TextBlock Text="$lblQuick" FontSize="11.5" Foreground="$fgMuted" Margin="0,0,0,6"/>
        <TextBox x:Name="TxtSecret" Height="32" Padding="8,5" FontFamily="Consolas" FontSize="13" Background="$bgWin" Foreground="$fgMain" BorderBrush="$bdr" Margin="0,0,0,8"/>
        <Grid Margin="0,0,0,10">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
            <TextBlock x:Name="TxtQuickCode" Text="--- ---" FontFamily="Consolas" FontSize="26" FontWeight="Bold" Foreground="$accent" VerticalAlignment="Center"/>
            <TextBlock x:Name="TxtQuickTimer" Text="" FontSize="12" FontWeight="SemiBold" Foreground="$fgMuted" Margin="12,0,0,0" VerticalAlignment="Center"/>
          </StackPanel>
          <Button x:Name="BtnCopyQuick" Grid.Column="1" Content="$lblCopy" Padding="14,6" Background="$accent" Foreground="White" BorderThickness="0" FontWeight="SemiBold" Cursor="Hand"/>
        </Grid>
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBox x:Name="TxtAccountLabel" Grid.Column="0" Height="30" Padding="8,4" FontSize="12.5" Background="$bgWin" Foreground="$fgMain" BorderBrush="$bdr" ToolTip="$lblAccName"/>
          <Button x:Name="BtnSaveTotp" Grid.Column="1" Content="$lblSave" Padding="12,5" Margin="8,0,0,0" Background="$bgWin" Foreground="$fgMain" BorderBrush="$bdr" FontWeight="SemiBold" Cursor="Hand"/>
        </Grid>
        <TextBlock x:Name="TxtTotpFeedback" Text="" FontSize="11.5" Foreground="$accent" Margin="0,6,0,0"/>
      </StackPanel>
    </Border>

    <TextBlock Grid.Row="2" Text="$lblSaved" FontSize="11" FontWeight="Bold" Foreground="$fgMuted" Margin="2,0,0,6"/>

    <Border Grid.Row="3" Background="$bgCard" BorderBrush="$bdr" BorderThickness="1" CornerRadius="10" Padding="8">
      <ScrollViewer VerticalScrollBarVisibility="Auto">
        <ItemsControl x:Name="VaultList">
          <ItemsControl.ItemTemplate>
            <DataTemplate>
              <Border BorderBrush="$bdr" BorderThickness="0,0,0,1" Padding="6,8">
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <StackPanel Grid.Column="0" VerticalAlignment="Center">
                    <TextBlock Text="{Binding Name}" FontWeight="SemiBold" FontSize="13" Foreground="$fgMain"/>
                    <TextBlock Text="{Binding TimerText}" FontSize="11" Foreground="$fgMuted"/>
                  </StackPanel>
                  <TextBlock Grid.Column="1" Text="{Binding Display}" FontFamily="Consolas" FontSize="18" FontWeight="Bold" Foreground="$accent" VerticalAlignment="Center" Margin="8,0,10,0"/>
                  <Button Grid.Column="2" Content="Copy" Tag="{Binding Code}" Padding="10,4" Margin="0,0,6,0" Background="$accent" Foreground="White" BorderThickness="0" FontWeight="SemiBold" Cursor="Hand"/>
                  <Button Grid.Column="3" Content="$lblDel" Tag="{Binding Name}" Padding="8,4" Background="Transparent" Foreground="#B42318" BorderBrush="$bdr" Cursor="Hand"/>
                </Grid>
              </Border>
            </DataTemplate>
          </ItemsControl.ItemTemplate>
        </ItemsControl>
      </ScrollViewer>
    </Border>
  </Grid>
</Window>
"@
    $dlg = [Windows.Markup.XamlReader]::Parse($xaml)
    if ($OwnerWindow) { $dlg.Owner = $OwnerWindow }
    $script:HubTotpWindow = $dlg

    $script:TotpVaultCache = @(Get-TotpVaultEntries)
    $updateTick = {
        if (-not $script:HubTotpWindow) { return }
        $txtSec = $script:HubTotpWindow.FindName('TxtSecret')
        $txtCode = $script:HubTotpWindow.FindName('TxtQuickCode')
        $txtTm = $script:HubTotpWindow.FindName('TxtQuickTimer')
        $res = if ($txtSec -and $txtSec.Text) { Get-TotpCode $txtSec.Text } else { $null }
        if ($res) {
            $txtCode.Text = $res.Display
            $txtTm.Text = "($($res.Remaining)s)"
        } else {
            $txtCode.Text = '--- ---'
            $txtTm.Text = ''
        }
        $rows = @()
        foreach ($e in @($script:TotpVaultCache)) {
            $c = Get-TotpCode $e.Secret
            if ($c) {
                $rows += [pscustomobject]@{ Name = $e.Name; Code = $c.Code; Display = $c.Display; TimerText = "Reset sau $($c.Remaining)s" }
            }
        }
        $vl = $script:HubTotpWindow.FindName('VaultList')
        if ($vl) { $vl.ItemsSource = $rows }
    }

    $dlg.FindName('ChkTopmost').Add_Checked({ if ($script:HubTotpWindow) { $script:HubTotpWindow.Topmost = $true } })
    $dlg.FindName('ChkTopmost').Add_Unchecked({ if ($script:HubTotpWindow) { $script:HubTotpWindow.Topmost = $false } })
    $dlg.FindName('TxtSecret').Add_TextChanged({ & $updateTick })
    $dlg.FindName('BtnCopyQuick').Add_Click({
        $txtSec = $script:HubTotpWindow.FindName('TxtSecret')
        $fb = $script:HubTotpWindow.FindName('TxtTotpFeedback')
        $res = if ($txtSec) { Get-TotpCode $txtSec.Text } else { $null }
        if ($res) {
            [Windows.Clipboard]::SetText($res.Code)
            $fb.Text = "$([char]0x0110)$([char]0x00E3) copy m$([char]0x00E3) $($res.Code) v$([char]0x00E0)o Clipboard!"
        } else {
            $fb.Text = "Secret Key ch$([char]0x01B0)a h$([char]0x1EE3)p l$([char]0x1EC7)."
        }
    })
    $dlg.FindName('BtnSaveTotp').Add_Click({
        $txtSec = $script:HubTotpWindow.FindName('TxtSecret')
        $txtAcc = $script:HubTotpWindow.FindName('TxtAccountLabel')
        $fb = $script:HubTotpWindow.FindName('TxtTotpFeedback')
        try {
            $label = if ($txtAcc -and $txtAcc.Text.Trim()) { $txtAcc.Text.Trim() } else { "Account-$(Get-Date -Format 'HHmmss')" }
            Set-TotpVaultEntry -Name $label -Secret $txtSec.Text
            $script:TotpVaultCache = @(Get-TotpVaultEntries)
            $txtSec.Text = ''; $txtAcc.Text = ''
            $fb.Text = "$([char]0x0110)$([char]0x00E3) l$([char]0x01B0)u 2FA cho [$label]."
            & $updateTick
        } catch {
            $fb.Text = "C$([char]0x1EA7)n nh$([char]0x1EAD)p Secret Key Base32 h$([char]0x1EE3)p l$([char]0x1EC7)."
        }
    })
    $dlg.FindName('VaultList').AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, [Windows.RoutedEventHandler]{
        param($sender, $e)
        $btn = $e.OriginalSource
        if ($btn -isnot [Windows.Controls.Button]) { return }
        $fb = $script:HubTotpWindow.FindName('TxtTotpFeedback')
        if ([string]$btn.Content -eq 'Copy') {
            $code = [string]$btn.Tag
            if ($code) {
                [Windows.Clipboard]::SetText($code)
                $fb.Text = "$([char]0x0110)$([char]0x00E3) copy m$([char]0x00E3) $code v$([char]0x00E0)o Clipboard!"
            }
        } else {
            $name = [string]$btn.Tag
            if ($name) {
                Remove-TotpVaultEntry -Name $name
                $script:TotpVaultCache = @(Get-TotpVaultEntries)
                $fb.Text = "$([char]0x0110)$([char]0x00E3) x$([char]0x00F3)a 2FA c$([char]0x1EE7)a [$name]."
                & $updateTick
            }
        }
    })

    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(500)
    $timer.Add_Tick($updateTick)
    $script:HubTotpTimer = $timer
    $dlg.Add_Closed({
        if ($script:HubTotpTimer) { $script:HubTotpTimer.Stop(); $script:HubTotpTimer = $null }
        $script:HubTotpWindow = $null
    })
    & $updateTick
    $timer.Start()
    $dlg.Show()
}
