package com.wanyue.cloud.common.mail;

import com.wanyue.cloud.modules.drive.storage.SecretCipher;
import com.wanyue.cloud.modules.ops.SystemPolicyService;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.mail.SimpleMailMessage;
import org.springframework.mail.javamail.JavaMailSender;
import org.springframework.mail.javamail.JavaMailSenderImpl;
import org.springframework.stereotype.Service;

import java.util.Properties;

@Service
public class SmtpMailService implements MailService {
    private final JavaMailSender fallbackMailSender;
    private final SystemPolicyService policyService;
    private final SecretCipher secretCipher;

    public SmtpMailService(JavaMailSender mailSender) {
        this(mailSender, null, null);
    }

    @Autowired
    public SmtpMailService(
            JavaMailSender mailSender,
            @Autowired(required = false) SystemPolicyService policyService,
            @Autowired(required = false) SecretCipher secretCipher) {
        this.fallbackMailSender = mailSender;
        this.policyService = policyService;
        this.secretCipher = secretCipher;
    }

    @Override
    public void sendText(String from, String to, String subject, String text) {
        String resolvedFrom = from;
        JavaMailSender sender = fallbackMailSender;
        if (policyService != null) {
            String host = policyService.getString("smtp_host", "").strip();
            if (!host.isEmpty()) {
                int port = policyService.getInt("smtp_port", 587, 1, 65535);
                String username = policyService.getString("smtp_username", "").strip();
                String configuredFrom = policyService.getString("smtp_from", "").strip();
                String cipherText = policyService.getString("smtp_password_cipher", "").strip();
                String password = (!cipherText.isEmpty() && secretCipher != null) ? secretCipher.decrypt(cipherText) : "";

                JavaMailSenderImpl dynamicSender = new JavaMailSenderImpl();
                dynamicSender.setHost(host);
                dynamicSender.setPort(port);
                if (!username.isEmpty()) dynamicSender.setUsername(username);
                if (!password.isEmpty()) dynamicSender.setPassword(password);
                dynamicSender.setDefaultEncoding("UTF-8");

                Properties props = dynamicSender.getJavaMailProperties();
                props.put("mail.transport.protocol", "smtp");
                props.put("mail.smtp.auth", String.valueOf(!username.isEmpty()));
                props.put("mail.smtp.connectiontimeout", "10000");
                props.put("mail.smtp.timeout", "10000");
                props.put("mail.smtp.writetimeout", "10000");
                if (port == 465) {
                    props.put("mail.smtp.ssl.enable", "true");
                } else {
                    props.put("mail.smtp.starttls.enable", "true");
                }
                sender = dynamicSender;
                if (!configuredFrom.isEmpty()) {
                    resolvedFrom = configuredFrom;
                } else if (!username.isEmpty()) {
                    resolvedFrom = username;
                }
            }
        }
        SimpleMailMessage message = new SimpleMailMessage();
        message.setFrom(resolvedFrom);
        message.setTo(to);
        message.setSubject(subject);
        message.setText(text);
        sender.send(message);
    }
}
