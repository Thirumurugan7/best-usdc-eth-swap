{
  $require($subjectPolicy == {{adminPolicyId}}),
  $require($subjectVault == {{vault}}),
  $require($subjectArgCount == 2),
  $require($arg0 != 0),
  $require($arg1 > 0 || $subjectNativeValue > 0),
  $require($transferNative($arg0, $subjectNativeValue)),
  $require(@token(circle/usdc).transfer($arg0 :: address, $arg1 :: uint256))
}
