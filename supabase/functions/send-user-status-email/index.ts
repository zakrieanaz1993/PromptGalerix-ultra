import "jsr:@supabase/functions-js/edge-runtime.d.ts";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, PUT, DELETE, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type, Authorization, X-Client-Info, Apikey",
};

interface EmailRequest {
  to: string;
  subject: string;
  userFullName: string;
  status: 'approved' | 'rejected';
  rejectionReason?: string;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response(null, {
      status: 200,
      headers: corsHeaders,
    });
  }

  try {
    const { to, subject, userFullName, status, rejectionReason }: EmailRequest = await req.json();

    if (!to || !userFullName || !status) {
      return new Response(
        JSON.stringify({ error: 'Missing required fields' }),
        {
          status: 400,
          headers: {
            ...corsHeaders,
            'Content-Type': 'application/json',
          },
        }
      );
    }

    // Build email content based on status
    let emailHtml = '';
    let emailText = '';

    if (status === 'approved') {
      emailHtml = `
        <div style="font-family: Arial, sans-serif; max-width: 600px; margin: 0 auto; padding: 20px;">
          <div style="background: linear-gradient(135deg, #667eea 0%, #764ba2 100%); padding: 30px; border-radius: 10px 10px 0 0; text-align: center;">
            <h1 style="color: white; margin: 0;">🎉 Account Approved!</h1>
          </div>
          <div style="background: #ffffff; padding: 30px; border: 1px solid #e5e7eb; border-top: none; border-radius: 0 0 10px 10px;">
            <p style="font-size: 16px; color: #374151; line-height: 1.6;">Hi ${userFullName},</p>
            <p style="font-size: 16px; color: #374151; line-height: 1.6;">
              Great news! Your account has been approved by our admin team. You now have full access to all features of our platform.
            </p>
            <div style="background: #f0fdf4; border-left: 4px solid #22c55e; padding: 15px; margin: 20px 0; border-radius: 5px;">
              <p style="margin: 0; color: #166534; font-weight: 600;">✅ Your account is now active!</p>
            </div>
            <p style="font-size: 16px; color: #374151; line-height: 1.6;">
              You can now log in and start using all the features available on the platform.
            </p>
            <div style="text-align: center; margin: 30px 0;">
              <a href="${Deno.env.get('APP_URL') || 'https://yourapp.com'}/login" style="background: linear-gradient(135deg, #667eea 0%, #764ba2 100%); color: white; padding: 12px 30px; text-decoration: none; border-radius: 5px; font-weight: 600; display: inline-block;">Log In Now</a>
            </div>
            <p style="font-size: 14px; color: #6b7280; line-height: 1.6; margin-top: 30px;">
              If you have any questions, please don't hesitate to contact our support team.
            </p>
            <p style="font-size: 14px; color: #6b7280; margin-top: 20px;">
              Best regards,<br>
              <strong>The Team</strong>
            </p>
          </div>
        </div>
      `;

      emailText = `Hi ${userFullName},\n\nGreat news! Your account has been approved by our admin team. You now have full access to all features of our platform.\n\nYou can now log in and start using all the features available on the platform.\n\nIf you have any questions, please don't hesitate to contact our support team.\n\nBest regards,\nThe Team`;
    } else if (status === 'rejected') {
      emailHtml = `
        <div style="font-family: Arial, sans-serif; max-width: 600px; margin: 0 auto; padding: 20px;">
          <div style="background: linear-gradient(135deg, #f97316 0%, #dc2626 100%); padding: 30px; border-radius: 10px 10px 0 0; text-align: center;">
            <h1 style="color: white; margin: 0;">Account Status Update</h1>
          </div>
          <div style="background: #ffffff; padding: 30px; border: 1px solid #e5e7eb; border-top: none; border-radius: 0 0 10px 10px;">
            <p style="font-size: 16px; color: #374151; line-height: 1.6;">Hi ${userFullName},</p>
            <p style="font-size: 16px; color: #374151; line-height: 1.6;">
              We regret to inform you that your account registration has been reviewed and could not be approved at this time.
            </p>
            ${rejectionReason ? `
              <div style="background: #fef2f2; border-left: 4px solid #ef4444; padding: 15px; margin: 20px 0; border-radius: 5px;">
                <p style="margin: 0 0 5px 0; color: #991b1b; font-weight: 600;">Reason:</p>
                <p style="margin: 0; color: #7f1d1d;">${rejectionReason}</p>
              </div>
            ` : ''}
            <p style="font-size: 16px; color: #374151; line-height: 1.6;">
              If you believe this is an error or would like to discuss this decision, please contact our support team.
            </p>
            <div style="text-align: center; margin: 30px 0;">
              <a href="${Deno.env.get('APP_URL') || 'https://yourapp.com'}/contact" style="background: linear-gradient(135deg, #f97316 0%, #dc2626 100%); color: white; padding: 12px 30px; text-decoration: none; border-radius: 5px; font-weight: 600; display: inline-block;">Contact Support</a>
            </div>
            <p style="font-size: 14px; color: #6b7280; margin-top: 20px;">
              Best regards,<br>
              <strong>The Team</strong>
            </p>
          </div>
        </div>
      `;

      emailText = `Hi ${userFullName},\n\nWe regret to inform you that your account registration has been reviewed and could not be approved at this time.${rejectionReason ? `\n\nReason: ${rejectionReason}` : ''}\n\nIf you believe this is an error or would like to discuss this decision, please contact our support team.\n\nBest regards,\nThe Team`;
    }

    // Log the email (in production, you would actually send the email here)
    console.log('Email would be sent to:', to);
    console.log('Subject:', subject);
    console.log('Status:', status);

    // In production, you would integrate with an email service like:
    // - Resend
    // - SendGrid
    // - AWS SES
    // - Mailgun
    // etc.

    // For now, we'll just return success
    return new Response(
      JSON.stringify({
        success: true,
        message: 'Email notification logged successfully',
        recipient: to,
        status: status
      }),
      {
        headers: {
          ...corsHeaders,
          'Content-Type': 'application/json',
        },
      }
    );
  } catch (error: unknown) {
    const errorMessage = error instanceof Error ? error.message : 'Unknown error';
    console.error('Error processing email request:', errorMessage);
    
    return new Response(
      JSON.stringify({ error: errorMessage }),
      {
        status: 500,
        headers: {
          ...corsHeaders,
          'Content-Type': 'application/json',
        },
      }
    );
  }
});

