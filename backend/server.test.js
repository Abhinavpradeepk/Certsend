const test = require('node:test');
const assert = require('node:assert/strict');
const { createGatewayServer } = require('./server');

const validEnv = {
  BREVO_API_KEY: 'test-key',
  BREVO_SENDER_EMAIL: 'sender@example.com',
  BREVO_SENDER_NAME: 'CertiSend Test',
  EMAIL_GATEWAY_TOKEN: 'secret-token',
  RATE_LIMIT_PER_HOUR: '10',
};

const samplePdfBase64 = Buffer.from('%PDF-1.4\n1 0 obj\n<<>>\nendobj\n%%EOF').toString('base64');

async function withServer(options, fn) {
  const server = createGatewayServer(options);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const address = server.address();
  const baseUrl = `http://127.0.0.1:${address.port}`;
  try {
    await fn(baseUrl);
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
}

test('GET /health reports configured state', async () => {
  await withServer({ env: validEnv }, async (baseUrl) => {
    const response = await fetch(`${baseUrl}/health`);
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.deepEqual(body, { status: 'ok', configured: true });
  });
});

test('POST /api/send-certificate rejects unauthorized requests', async () => {
  await withServer({ env: validEnv }, async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/send-certificate`, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        authorization: 'Bearer wrong-token',
      },
      body: JSON.stringify({}),
    });
    assert.equal(response.status, 401);
  });
});

test('POST /api/send-certificate rejects non-PDF attachments', async () => {
  await withServer({ env: validEnv }, async (baseUrl) => {
    const response = await fetch(`${baseUrl}/api/send-certificate`, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        authorization: 'Bearer secret-token',
      },
      body: JSON.stringify({
        to: 'student@example.com',
        subject: 'Your Certificate',
        body: 'Attached',
        attachmentName: 'cert.pdf',
        attachmentContent: Buffer.from('not-a-pdf').toString('base64'),
      }),
    });
    assert.equal(response.status, 400);
  });
});

test('POST /api/send-certificate delivers individual PDF email', async () => {
  const sentPayloads = [];
  await withServer(
    {
      env: validEnv,
      sendThroughBrevo: async (payload) => {
        sentPayloads.push(payload);
        return { messageId: '<msg-123>' };
      },
    },
    async (baseUrl) => {
      const response = await fetch(`${baseUrl}/api/send-certificate`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          authorization: 'Bearer secret-token',
        },
        body: JSON.stringify({
          to: 'abhinav@example.com',
          toName: 'Abhinav Pradeep',
          subject: 'Certificate for Abhinav Pradeep',
          body: 'Dear Abhinav Pradeep, attached is your certificate.',
          attachmentName: 'CERT_001_Abhinav_Pradeep.pdf',
          attachmentContent: samplePdfBase64,
        }),
      });
      assert.equal(response.status, 200);
      const body = await response.json();
      assert.equal(body.messageId, '<msg-123>');
      assert.equal(sentPayloads.length, 1);
      assert.equal(sentPayloads[0].to, 'abhinav@example.com');
      assert.equal(sentPayloads[0].toName, 'Abhinav Pradeep');
      assert.equal(sentPayloads[0].attachmentName, 'CERT_001_Abhinav_Pradeep.pdf');
    },
  );
});
