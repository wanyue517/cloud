package com.wanyue.cloud.modules.drive.personal;

import com.wanyue.cloud.common.result.R;
import com.wanyue.cloud.common.security.UserIdPrincipal;
import com.wanyue.cloud.modules.drive.personal.PersonalAndBatchService.*;
import jakarta.validation.Valid;
import org.springframework.core.io.FileSystemResource;
import org.springframework.http.*;
import org.springframework.security.core.Authentication;
import org.springframework.web.bind.annotation.*;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.List;

@RestController
@RequestMapping("/api/v1")
public class PersonalAndBatchController {
    private final PersonalAndBatchService service;

    public PersonalAndBatchController(PersonalAndBatchService service) {
        this.service = service;
    }

    private static long user(Authentication auth) {
        return ((UserIdPrincipal) auth.getPrincipal()).userId();
    }

    @PostMapping("/spaces/{space}/private/unlock")
    public R<UnlockPrivateResult> unlockPrivate(Authentication auth, @PathVariable long space, @Valid @RequestBody UnlockPrivateInput input) {
        return R.ok(service.unlockPrivateSpace(user(auth), space, input));
    }

    @PostMapping("/spaces/{space}/private/lock")
    public R<Void> lockPrivate(Authentication auth, @PathVariable long space) {
        service.lockPrivateSpace(user(auth), space);
        return R.ok();
    }

    @GetMapping("/me/private/password/status")
    public R<VaultPasswordStatus> vaultPasswordStatus(Authentication auth) {
        return R.ok(service.vaultPasswordStatus(user(auth)));
    }

    @PostMapping("/me/private/password/setup")
    public R<VaultPasswordStatus> setupVaultPassword(Authentication auth, @Valid @RequestBody SetupVaultPasswordInput input) {
        return R.ok(service.setupVaultPassword(user(auth), input));
    }

    @PutMapping("/me/private/password")
    public R<VaultPasswordStatus> changeVaultPassword(Authentication auth, @Valid @RequestBody ChangeVaultPasswordInput input) {
        return R.ok(service.changeVaultPassword(user(auth), input));
    }

    @PostMapping("/me/private/password/reset")
    public R<VaultPasswordStatus> resetVaultPassword(Authentication auth, @Valid @RequestBody ResetVaultPasswordInput input) {
        return R.ok(service.resetVaultPassword(user(auth), input));
    }

    @PostMapping("/me/private/unlock")
    public R<UnlockPrivateResult> unlockVault(Authentication auth, @Valid @RequestBody UnlockPrivateInput input) {
        return R.ok(service.unlockVault(user(auth), input));
    }

    @PostMapping("/me/private/biometric/enroll")
    public R<VaultEnrollment> enrollVault(Authentication auth, @Valid @RequestBody EnrollVaultInput input) {
        return R.ok(service.enrollVault(user(auth), input));
    }

    @PostMapping("/me/private/biometric/unlock")
    public R<UnlockPrivateResult> unlockVaultBiometric(Authentication auth, @Valid @RequestBody VaultBiometricInput input) {
        return R.ok(service.unlockVaultBiometric(user(auth), input));
    }

    @PostMapping("/me/private/biometric/revoke")
    public R<Void> revokeVaultBiometric(Authentication auth, @Valid @RequestBody RevokeVaultInput input) {
        service.revokeVaultBiometric(user(auth), input.deviceId());
        return R.ok();
    }

    @PostMapping("/me/private/lock-current")
    public R<Void> lockCurrentPrivateSession(Authentication auth) {
        service.lockCurrentPrivateSession(user(auth));
        return R.ok();
    }

    @PostMapping("/me/private/lock")
    public R<Void> lockVault(Authentication auth) {
        service.lockVault(user(auth));
        return R.ok();
    }

    @GetMapping("/me/private/overview")
    public R<PersonalAndBatchService.PrivateOverview> privateOverview(Authentication auth) {
        return R.ok(service.privateOverview(user(auth)));
    }

    @PutMapping("/me/private/spaces/{space}")
    public R<Void> setSpacePrivate(Authentication auth, @PathVariable long space, @RequestParam boolean enabled) {
        service.setSpacePrivate(user(auth), space, enabled);
        return R.ok();
    }

    @PostMapping("/spaces/{space}/batch/execute")
    public R<BatchJobView> executeBatch(Authentication auth, @PathVariable long space, @Valid @RequestBody BatchExecuteInput input) {
        return R.ok(service.executeBatch(user(auth), space, input));
    }

    @PostMapping("/spaces/{space}/batch/zip")
    public R<BatchJobView> createZip(Authentication auth, @PathVariable long space, @Valid @RequestBody ZipBatchInput input) throws IOException {
        return R.ok(service.createZipDownloadJob(user(auth), space, input));
    }

    @GetMapping("/batch/jobs/{jobId}/download")
    public ResponseEntity<FileSystemResource> downloadZip(Authentication auth, @PathVariable long jobId) {
        Path zip = service.resolveZipArtifact(user(auth), jobId);
        return ResponseEntity.ok()
                .header(HttpHeaders.CONTENT_DISPOSITION, ContentDisposition.attachment().filename("cloudlane-batch-" + jobId + ".zip", StandardCharsets.UTF_8).build().toString())
                .header("X-Content-Type-Options", "nosniff")
                .cacheControl(CacheControl.noStore())
                .contentType(MediaType.APPLICATION_OCTET_STREAM)
                .body(new FileSystemResource(zip));
    }

    @GetMapping("/me/preferences")
    public R<UserPreferences> getPreferences(Authentication auth) {
        return R.ok(service.getPreferences(user(auth)));
    }

    @PutMapping("/me/preferences")
    public R<UserPreferences> updatePreferences(Authentication auth, @RequestBody UserPreferences input) {
        return R.ok(service.updatePreferences(user(auth), input));
    }

    @PostMapping("/spaces/{space}/nodes/{id}/access")
    public R<Void> recordAccess(Authentication auth, @PathVariable long space, @PathVariable long id) {
        service.recordAccess(user(auth), space, id);
        return R.ok();
    }

    @GetMapping("/recent")
    public R<List<RecentAccessItem>> listRecent(Authentication auth) {
        return R.ok(service.listRecent(user(auth)));
    }

    @GetMapping("/spaces/{space}/nodes/{id}/progress")
    public R<FileProgressView> getFileProgress(Authentication auth, @PathVariable long space, @PathVariable long id) {
        return R.ok(service.getFileProgress(user(auth), space, id));
    }

    @PutMapping("/spaces/{space}/nodes/{id}/progress")
    public R<FileProgressView> saveFileProgress(
            Authentication auth,
            @PathVariable long space,
            @PathVariable long id,
            @Valid @RequestBody FileProgressInput input) {
        return R.ok(service.saveFileProgress(user(auth), space, id, input));
    }
}
