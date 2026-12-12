Add-Type -AssemblyName System.Windows.Forms
$form = [System.Windows.Forms.Form]::new()
$form.Text = 'native. test window'
try { [System.Windows.Forms.Application]::Run($form) }
finally { $form.Dispose() }
